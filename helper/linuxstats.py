"""Linux numbers from /proc and /sys, with no dependencies. The same shape as macstats.py."""
import os, re, socket, subprocess, threading, time

from agents import usage

CLK = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")
_lock = threading.Lock()
_cache = {"t": -99.0, "data": None}
_prev = {"cpu": None, "procs": {}, "net": None, "disk": None, "t": None}


def _read(path, default=""):
    try:
        with open(path) as f:
            return f.read()
    except Exception:
        return default


def cpu_times():
    out = []
    for line in _read("/proc/stat").splitlines():
        if line.startswith("cpu"):
            p = line.split()
            v = list(map(int, p[1:9]))
            idle = v[3] + v[4]
            out.append((sum(v), idle))
    return out  # [total, cpu0, cpu1, ...]


def meminfo():
    m = {}
    for line in _read("/proc/meminfo").splitlines():
        k, _, rest = line.partition(":")
        m[k] = int(rest.split()[0]) * 1024
    return m


def net_bytes():
    """{interface: (received, sent)} for real network cards. Tailscale, bridges and containers would count traffic twice."""
    out = {}
    for line in _read("/proc/net/dev").splitlines()[2:]:
        name, _, rest = line.partition(":")
        name = name.strip()
        if name == "lo":
            continue
        f = rest.split()
        out[name] = (int(f[0]), int(f[8]))
    cards = {n: v for n, v in out.items() if os.path.exists(f"/sys/class/net/{n}/device")}
    if cards: return cards
    # a container has no card of its own: use the way out
    way = {r[0] for r in map(str.split, _read("/proc/net/route").splitlines()[1:]) if len(r) > 1 and r[1] == "00000000"}
    return {n: v for n, v in out.items() if n in way} or out


DISK_RE = re.compile(r"^(sd[a-z]+|vd[a-z]+|xvd[a-z]+\d*|nvme\d+n\d+|mmcblk\d+)$")


def disk_io():
    """{disk: (read, written)} in bytes"""
    out = {}
    for line in _read("/proc/diskstats").splitlines():
        f = line.split()
        if len(f) >= 10 and DISK_RE.match(f[2]):
            out[f[2]] = (int(f[5]) * 512, int(f[9]) * 512)
    # some Xen machines list only xvda1; elsewhere it is part of xvda
    return {n: v for n, v in out.items() if n.rstrip("0123456789") == n or not n.startswith("xvd") or n.rstrip("0123456789") not in out}


def rates(new, old, dt):
    """Bytes per second in both directions, over what is in both readings. Something unplugged can't make them negative."""
    if not new or not old or dt <= 0: return None
    both = [(new[n], old[n]) for n in new if n in old]
    return [sum(max(0, a[i] - b[i]) for a, b in both) / dt for i in (0, 1)]


def temps():
    out = []
    base = "/sys/class/hwmon"
    try:
        for h in sorted(os.listdir(base)):
            d = os.path.join(base, h)
            name = _read(os.path.join(d, "name")).strip()
            for fn in sorted(os.listdir(d)):
                if fn.startswith("temp") and fn.endswith("_input"):
                    v = _read(os.path.join(d, fn)).strip()
                    if not v:
                        continue
                    lab = _read(os.path.join(d, fn.replace("_input", "_label"))).strip()
                    out.append({"name": f"{name} {lab}".strip(), "c": int(v) / 1000})
    except Exception:
        pass
    return out


def gpu():
    try:
        r = subprocess.run(
            ["nvidia-smi", "--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu",
             "--format=csv,noheader,nounits"], capture_output=True, text=True, timeout=3)
        def num(x):
            try: return float(x)
            except ValueError: return 0.0           # "[N/A]", as on cards that share the computer's memory
        g = []
        for line in r.stdout.strip().splitlines():
            f = [x.strip() for x in line.rsplit(",", 4)]
            if len(f) == 5:
                g.append({"name": f[0], "util": num(f[1]), "mem_used": num(f[2]) * 2**20, "mem_total": num(f[3]) * 2**20, "temp": num(f[4])})
        return g
    except Exception:
        return []


def exe_path(pid):
    try:
        return os.readlink(f"/proc/{pid}/exe").removesuffix(" (deleted)")   # as after an update
    except OSError:
        return None


def procs(dt):
    prev = _prev["procs"]
    cur, rows, tree = {}, [], {}
    users = {}
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        st = _read(f"/proc/{pid}/stat")
        if not st:
            continue
        try:
            comm = st[st.index("(") + 1:st.rindex(")")]
            f = st[st.rindex(")") + 2:].split()
            ppid, ticks = int(f[1]), int(f[11]) + int(f[12])
            rss = int(f[21]) * PAGE
        except Exception:
            continue
        if not any(ch.isalpha() for ch in comm):
            # e.g. the claude CLI binary is named after its version ("2.1.353")
            exe = _read(f"/proc/{pid}/cmdline").split("\0")[0]
            comm = "claude" if "/claude/" in exe else (os.path.basename(exe) or comm)
        cur[pid] = ticks
        cpu = max(0, ticks - prev.get(pid, ticks)) / CLK / dt * 100 if dt else 0
        tree[int(pid)] = (ppid, exe_path(pid), comm, cpu, rss)
        rows.append({"pid": int(pid), "name": comm, "cpu": round(cpu, 1), "rss": rss})
    _prev["procs"] = cur
    # group by name so 30 chrome renderers read as one line
    groups = {}
    for r in rows:
        g = groups.setdefault(r["name"], {"name": r["name"], "cpu": 0, "rss": 0, "n": 0})
        g["cpu"] += r["cpu"]; g["rss"] += r["rss"]; g["n"] += 1
    gl = sorted(groups.values(), key=lambda g: (g["cpu"], g["rss"]), reverse=True)
    for g in gl:
        g["cpu"] = round(g["cpu"], 1)
    return {"count": len(rows), "by_cpu": gl[:8], "by_mem": sorted(groups.values(), key=lambda g: g["rss"], reverse=True)[:8]}, \
        usage(tree, os.cpu_count() or 1, lambda pid: _read(f"/proc/{pid}/cmdline").split("\0"))


def services(names):
    out = []
    for n in names:
        try:
            r = subprocess.run(["systemctl", "--user", "is-active", n], capture_output=True, text=True, timeout=3)
            s = r.stdout.strip() or "unknown"
        except Exception:
            s = "unknown"
        if s == "inactive":
            # skip units that do not exist at all
            r2 = subprocess.run(["systemctl", "--user", "cat", n], capture_output=True, text=True)
            if r2.returncode != 0:
                continue
        out.append({"name": n, "state": s})
    return out


def _measure():
    """Processor, network, disk and programs since the last call, which becomes the new starting point."""
    now, ct, nb, db = time.monotonic(), cpu_times(), net_bytes(), disk_io()
    dt = now - _prev["t"] if _prev["t"] else 0
    cpu, pc = [], _prev["cpu"]
    if pc and len(pc) == len(ct):
        for (t1, i1), (t0, i0) in zip(ct, pc):
            dtt = t1 - t0
            cpu.append(min(100, max(0, round(100 * (1 - (i1 - i0) / dtt), 1))) if dtt else 0)
    n, d = rates(nb, _prev["net"], dt), rates(db, _prev["disk"], dt)
    p, agents = procs(dt)
    _prev.update(cpu=ct, net=nb, disk=db, t=now)
    return cpu, n and {"rx": n[0], "tx": n[1]}, d and {"read": d[0], "write": d[1]}, p, agents


def snapshot(names=()):
    """Shared by everyone who asks within 1.5 seconds, so two phones don't measure over a few milliseconds."""
    with _lock:
        now = time.monotonic()
        if _cache["data"] and now - _cache["t"] < 1.5: return _cache["data"]
        if _prev["t"] is None or now - _prev["t"] > 15:         # an old starting point would give an average
            _measure(); time.sleep(0.6)
        data = _collect(names)
        _cache.update(t=time.monotonic(), data=data)
        return data


def _collect(names):
    cpu, net, disk, p, agents = _measure()
    m = meminfo()
    st = os.statvfs("/")
    return {
        "host": socket.gethostname(),
        "time": time.time(),
        "uptime": float(_read("/proc/uptime", "0").split()[0]),
        "load": [float(x) for x in _read("/proc/loadavg", "0 0 0").split()[:3]],
        "cpu": {"total": cpu[0] if cpu else None, "cores": cpu[1:]},
        "mem": {"total": m.get("MemTotal", 0), "available": m.get("MemAvailable", 0),
                "swap_total": m.get("SwapTotal", 0), "swap_free": m.get("SwapFree", 0)},
        "disk": {"total": st.f_blocks * st.f_frsize, "free": st.f_bavail * st.f_frsize, "io": disk},
        "net": net,
        "temps": temps(),
        "gpu": gpu(),
        "procs": p,
        "agents": agents,
        "services": services(names),
    }

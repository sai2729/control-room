"""This Mac's numbers: processor, memory, storage, network, battery and the busiest apps."""
import os, re, socket, threading, time
import psutil

from agents import usage

_lock = threading.Lock()
_cache = {"t": 0.0, "data": None}
_prev = {"t": None, "net": None, "disk": None, "cpu": None}


def _args(pid):
    try: return psutil.Process(pid).cmdline()
    except (psutil.Error, OSError): return []


def _procs():
    groups, count, tree = {}, 0, {}
    for p in psutil.process_iter():
        count += 1
        try:
            with p.oneshot():
                name, cpu, rss = p.name(), p.cpu_percent(None), p.memory_info().rss
                parent = p.ppid()
        except (psutil.Error, OSError):
            continue                        # other users' processes can't be read
        try: exe = p.exe()
        except (psutil.Error, OSError): exe = None
        tree[p.pid] = (parent, exe, name, cpu, rss)
        g = groups.setdefault(name, {"name": name, "cpu": 0.0, "rss": 0, "n": 0})
        g["cpu"] += cpu; g["rss"] += rss; g["n"] += 1
    for g in groups.values():
        g["cpu"] = round(g["cpu"], 1)
    top = lambda key: sorted(groups.values(), key=lambda g: g[key], reverse=True)[:8]
    return {"count": count, "by_cpu": top("cpu"), "by_mem": top("rss")}, usage(tree, psutil.cpu_count() or 1, _args)


def _net():
    """Real network cards only: loopback and VPN tunnels would count the same traffic again."""
    nics = [v for k, v in psutil.net_io_counters(pernic=True).items() if re.fullmatch(r"en\d+", k)]
    return sum(v.bytes_recv for v in nics), sum(v.bytes_sent for v in nics)


def snapshot():
    with _lock:
        now = time.monotonic()
        if _cache["data"] and now - _cache["t"] < 1.5:
            return _cache["data"]
        if _prev["t"] is None or now - _prev["t"] > 15:
            _measure()                      # old baseline: rates would be an average over the whole gap
            time.sleep(0.6)
        return _measure()


def _measure():
    now = time.monotonic()
    first = _prev["t"] is None
    dt = 0 if first else now - _prev["t"]
    # own deltas: psutil.cpu_percent keeps its state per thread, and every request is a new thread
    ct = [(sum(c), c.idle) for c in psutil.cpu_times(percpu=True)]
    cores = [round(min(100, max(0, 100 * (1 - (i1 - i0) / (t1 - t0)))), 1) if t1 > t0 else 0.0
             for (t1, i1), (t0, i0) in zip(ct, _prev["cpu"] or [])]
    n, d = _net(), psutil.disk_io_counters()
    net = disk_io = None
    if dt:
        rate = lambda a, b: max(0, a - b) / dt
        net = {"rx": rate(n[0], _prev["net"][0]), "tx": rate(n[1], _prev["net"][1])}
        disk_io = {"read": rate(d.read_bytes, _prev["disk"].read_bytes), "write": rate(d.write_bytes, _prev["disk"].write_bytes)}
    _prev.update(t=now, net=n, disk=d, cpu=ct)
    m, sw = psutil.virtual_memory(), psutil.swap_memory()
    st = os.statvfs("/System/Volumes/Data")
    b = psutil.sensors_battery()
    procs, agents = _procs()
    data = {
        "host": socket.gethostname().split(".")[0],
        "time": time.time(),
        "uptime": time.time() - psutil.boot_time(),
        "load": list(os.getloadavg()),
        "cpu": {"total": round(sum(cores) / len(cores), 1) if cores else None, "cores": cores},
        "mem": {"total": m.total, "available": m.available, "swap_total": sw.total, "swap_free": sw.free},
        "disk": {"total": st.f_blocks * st.f_frsize, "free": st.f_bavail * st.f_frsize, "io": disk_io},
        "net": net, "temps": [], "gpu": [], "procs": procs, "agents": agents, "services": [],
        "battery": {"percent": b.percent, "charging": bool(b.power_plugged)} if b else None,
    }
    _cache.update(t=time.monotonic(), data=data)
    return data

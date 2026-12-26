"""Simulated evenings, to check when alerts go out and that the Mac still gets to sleep. Run: venv/bin/python test_sleepwatch.py"""
from sleepwatch import GRACE, TICK, Decider

def sim(act=lambda t: 0, block=lambda t: [], keep={}, remote=lambda t: 0, hours=8):
    d, warns, free, B = Decider(), [], None, 10**6
    for t in range(0, hours * 3600, TICK):
        if t in keep: d.keep(t + B, keep[t])
        left = max(0, act(t) + 7200 - t)
        if d.step(t + B, t, left, block(t), remote(t) and remote(t) + B): warns.append(t)
        free = None if left > 0 or block(t) or d.hold else t if free is None else free
        if free is not None and t - free >= GRACE: return warns, t
    return warns, None

def check(name, got, alerts, sleeps):
    w, s = got
    ok = len(w) == alerts and (s is not None) == sleeps and (not sleeps or 270 <= s - w[-1] <= 330)
    print("ok  " if ok else "FAIL", name, "| alerts at", [round(x / 60) for x in w], "min, sleeps at", s and round(s / 60), "min")
    return ok

r = [check("nobody there", sim(), 1, True),
     check("Keep Awake after the alert", sim(keep={117 * 60: 7200}), 2, True),
     check("a program busy until 200 min", sim(block=lambda t: ["x"] if t < 12000 else []), 1, True),
     check("used again at 118 min", sim(act=lambda t: 7080 if t >= 7080 else 0), 2, True),
     check("remote control at 100 min", sim(remote=lambda t: 13200 if t >= 6000 else 0), 1, True),
     check("busy 12 min, free 1 min, forever", sim(block=lambda t: ["x"] if t % 780 < 720 else []), 0, False)]
for name, end, blk in (("charger", 7000, []), ("battery", 1000, []), ("battery, program busy before", 300, ["x"])):
    d, now, mono, bad = Decider(), 0, 0, 0
    for _ in range(40): d.step(now, mono, max(0, end - now), blk); now += TICK; mono += TICK
    while now < 8 * 3600:                   # asleep, waking in the background for 40 s every 15 minutes
        now += 900
        for i in range(4):
            bad += d.step(now, mono, max(0, end - now), blk if i < 2 else []) or d.hold; now += TICK; mono += TICK
    d.step(now, mono, 7200, [])
    r.append(not bad and d.state == "awake"); print("ok  " if r[-1] else "FAIL", "lid closed on", name)
raise SystemExit(not all(r))

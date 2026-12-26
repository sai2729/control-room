"""Run with: venv/bin/python test_limits.py"""
import datetime as dt, json
from zoneinfo import ZoneInfo
from limits import parse, reset_time
Z = ZoneInfo("America/Chicago")
at = lambda *a: dt.datetime(*a, tzinfo=Z).timestamp()
now = at(2026, 12, 26, 13, 25)
assert reset_time("Resets6pm(America/Chicago)·25mof5h", now) == at(2026, 12, 26, 18)
assert reset_time("Resets 1:30am (America/Chicago)", now) == at(2026, 12, 27, 1, 30)
assert reset_time("Resets 12am (America/Chicago)", now) == at(2026, 12, 27)
assert reset_time("Resets 12pm (America/Chicago)", now) == at(2026, 12, 27, 12)
assert reset_time("ResetsDec29at8pm(America/Chicago)·day4of7", now) == at(2026, 12, 29, 20)
assert reset_time("Resets Jan 2 at 9:15am (America/Chicago)", now) == at(2027, 1, 2, 9, 15)
assert reset_time("ResetsJan5,2027,8pm(America/Chicago)·day1of7", now) == reset_time("Resets Jan 5, 2027 at 8pm (America/Chicago)", now) == at(2027, 1, 5, 20)
six = at(2026, 12, 26, 18)
assert reset_time("Resets6pm(America/Chicago)·5hof5h", six + 20, 300) == six and reset_time("Resets 1am (America/Chicago)", at(2026, 12, 26, 21), 300) == at(2026, 12, 27, 1)
for bad in (None, "", "soon", "Resets 6pm (Nowhere/Land)", "Resets Feb 31 at 6pm (America/Chicago)"): assert reset_time(bad, now) is None, bad
claude = [{"provider": "claude", "usage": {"accountEmail": "a@b.c", "primary": {"usedPercent": 6, "windowMinutes": 300, "resetDescription": "Resets6pm(America/Chicago)·25mof5h"},
    "secondary": {"usedPercent": 65, "windowMinutes": 10080, "resetDescription": "ResetsDec29at8pm(America/Chicago)·day4of7"},
    "extraRateWindows": [{"title": "Fable only", "window": {"windowMinutes": 10080, "usedPercent": 48, "resetsAt": "2026-12-30T02:00:00Z"}}]}}]
w = parse(json.dumps(claude), "claude", now)
assert [(x["label"], x["used"]) for x in w] == [("5-hour", 6), ("Weekly", 65), ("Fable weekly", 48)] and "a@b.c" not in json.dumps(w)
assert w[2]["resets_at"] == at(2026, 12, 29, 20)
codex = [{"provider": "codex", "usage": {"secondary": {"usedPercent": 88, "windowMinutes": 10080, "resetsAt": "2027-01-01T22:52:09Z"}}}]
t = dt.datetime(2026, 12, 26, 19, 24, 53, tzinfo=dt.timezone.utc).timestamp()
left = parse(json.dumps(codex), "codex", t)[0]["runs_out_at"] - t
assert abs(left - 10086) < 60, left        # CodexBar itself said 10086 seconds
two = parse('[{"provider":"claude","usage":{"secondary":{"usedPercent":65,"windowMinutes":10080},"tertiary":{"usedPercent":12,"windowMinutes":10080}}}]', "claude", now)
assert [(x["id"], x["label"]) for x in two] == [("0", "Weekly"), ("1", "Model weekly")]
# the same numbers as CodexBar's menu on 2026-12-26 at 1:45 PM: 13% in deficit, 5% in reserve, 77% in deficit
def pace(used, resets, t, minutes=10080):
    x = parse(json.dumps([{"provider": "codex", "usage": {"primary": {"usedPercent": used, "windowMinutes": minutes, "resetsAt": resets}}}]), "codex", t)[0]
    return x["expected"] and round(used - x["expected"]), x["runs_out_at"]
t = at(2026, 12, 26, 13, 45)
assert pace(66, "2026-12-30T02:00:00Z", t)[0] == 13 and pace(48, "2026-12-30T02:00:00Z", t) == (-5, None) and pace(89, "2027-01-01T22:52:09Z", t)[0] == 77
assert pace(66, "2026-12-30T02:00:00Z", t)[1] and pace(0, "2026-12-30T02:00:00Z", t)[1] is None
assert pace(9, "2026-12-27T00:41:00Z", t, 300) == (None, None) and pace(100, "2026-12-30T02:00:00Z", t) == (None, None)
try: parse('[{"provider":"claude","error":{"message":"no"}}]', "claude", now); assert False
except RuntimeError as e: assert str(e) == "no"
print("ok")

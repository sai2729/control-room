"""Claude Code and Codex usage limits, read with CodexBar's own command (github.com/steipete/CodexBar, MIT).

Claude comes from Claude Code's /usage screen and Codex from its usage service, both through CodexBar.
Only percentages and times are kept: account names, emails and credentials are never read into the answer.
"""
import datetime as dt, json, os, re, shutil, signal, subprocess, threading, time
from zoneinfo import ZoneInfo

COMMANDS = ("/opt/homebrew/bin/codexbar", "/usr/local/bin/codexbar", "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI")
# id, name, CodexBar source, seconds between readings (Claude's starts Claude Code each time, so it is slower)
PROVIDERS = (("claude", "Claude", "cli", 180), ("codex", "Codex", "oauth", 60))
TIMEOUT = 110               # CodexBar may try Claude up to three times before giving up
MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
RESET = re.compile(r"resets(?:([a-z]{3})[a-z]*(\d{1,2}),?(20\d\d)?,?(?:at)?)?(\d{1,2})(?::(\d\d))?(am|pm)\(([\w/+-]+)\)")


def _iso(s):
    try: return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
    except (AttributeError, ValueError): return None


def reset_time(text, now, minutes=None):
    """Claude Code sometimes gives only words, like "Resets 6pm (America/Chicago)". Returns None if they don't parse."""
    m = RESET.match(re.sub(r"\s", "", text or "").lower())
    if not m: return None
    month, day, year, hour, minute, half, zone = m.groups()
    try:
        # zone names are case-sensitive, so take it from the original text
        here = dt.datetime.fromtimestamp(now, ZoneInfo(re.search(r"\(([^)]+)\)", text).group(1).strip()))
        t = here.replace(hour=int(hour) % 12 + (12 if half == "pm" else 0), minute=int(minute or 0), second=0, microsecond=0)
        if month:
            t = t.replace(year=int(year or here.year), month=MONTHS.index(month) + 1, day=int(day))
            if not year and t < here - dt.timedelta(days=1): t = t.replace(year=t.year + 1)
        elif t <= here:
            # a window can't reset later than its own length from now, so then it has just reset
            if not minutes or t + dt.timedelta(days=1) - here <= dt.timedelta(minutes=minutes + 5): t += dt.timedelta(days=1)
        return t.timestamp()
    except (ValueError, KeyError, OSError): return None


def window(w, label, now):
    used, minutes = w.get("usedPercent"), w.get("windowMinutes")
    if not isinstance(used, (int, float)): return None
    resets = _iso(w.get("resetsAt")) or reset_time(w.get("resetDescription"), now, minutes)
    out = {"label": label or {300: "5-hour", 10080: "Weekly"}.get(minutes, "Limit"), "used": min(100, max(0, used)),
           "resets_at": resets, "runs_out_at": None, "expected": None}
    if resets and minutes and used < 100:
        length = minutes * 60
        gone = length - (resets - now)
        # As CodexBar's pace: an even use of the limit would be at `expected` percent by now. The start of a window says nothing yet.
        if length * 0.03 <= gone < length: out["expected"] = round(100 * gone / length, 2)
        # at the average speed so far
        if out["expected"] and used > 0:
            end = now + (100 - used) * gone / used
            if end < resets: out["runs_out_at"] = end
    return out


def parse(text, provider, now):
    """The windows in CodexBar's JSON, or an error to show."""
    row = next(r for r in json.loads(text) if r.get("provider") == provider)
    if row.get("error"): raise RuntimeError(str(row["error"].get("message") or "CodexBar couldn't read it")[:160])
    u = row.get("usage") or {}
    # CodexBar puts a separate Opus or Sonnet limit in "tertiary" without saying which
    found = [window(u[k], "Model weekly" if k == "tertiary" else None, now) for k in ("primary", "secondary", "tertiary") if u.get(k)]
    found += [window(x["window"], re.sub(r" only$", " weekly", str(x.get("title") or ""))[:40], now) for x in u.get("extraRateWindows") or [] if x.get("window")]
    found = [{**w, "id": str(i)} for i, w in enumerate(w for w in found if w)]
    if not found: raise RuntimeError("No limits in CodexBar's answer")
    return found


class Limits:
    def __init__(self, log):
        self.log, self.lock = log, threading.Lock()
        self.rows = {p[0]: {"id": p[0], "name": p[1], "at": None, "windows": [], "error": None} for p in PROVIDERS}
        self.tried, self.busy = {}, set()

    @staticmethod
    def available(): return Limits._command() is not None

    @staticmethod
    def _command(): return next((c for c in COMMANDS if os.path.exists(c)), None) or shutil.which("codexbar")

    def status(self):
        """The last readings, at once. Asking also starts a new reading when the last is old, so nothing runs while no app is open."""
        now = time.time()                   # monotonic() stands still while the Mac sleeps
        with self.lock:
            for p in PROVIDERS:
                if p[0] not in self.busy and not 0 <= now - self.tried.get(p[0], 0) <= p[3]:
                    self.busy.add(p[0])
                    threading.Thread(target=self._read, args=(p,), daemon=True).start()
            return {"providers": [{**self.rows[p[0]], "reading": p[0] in self.busy} for p in PROVIDERS]}

    def _read(self, p):
        change = {}
        try:
            text = self._run(["usage", "--provider", p[0], "--source", p[2], "--format", "json", "--json-only"])
            change = {"windows": parse(text, p[0], time.time()), "at": time.time(), "error": None}
        except subprocess.TimeoutExpired: change = {"error": "CodexBar took too long to answer"}
        except FileNotFoundError: change = {"error": "CodexBar isn't installed on this computer"}
        except RuntimeError as e: change = {"error": str(e)}
        except Exception as e:
            self.log("limits", p[0], repr(e))
            change = {"error": "Couldn't understand CodexBar's answer"}
        finally:
            with self.lock:
                if change.get("error") and change["error"] != self.rows[p[0]]["error"]: self.log("limits", p[0], change["error"])
                self.rows[p[0]] = {**self.rows[p[0]], **change}
                self.tried[p[0]] = time.time()
                self.busy.discard(p[0])

    @staticmethod
    def _run(args):
        cmd = Limits._command()
        if not cmd: raise FileNotFoundError
        cmd = os.path.realpath(cmd)         # inside the app, CodexBar finds its watchdog, which cleans up Claude Code
        home = os.path.expanduser("~")
        env = {**os.environ, "PATH": f"{home}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"}
        p = subprocess.Popen([cmd, *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             text=True, env=env, cwd=home, start_new_session=True)
        try: return p.communicate(timeout=TIMEOUT)[0]
        except subprocess.TimeoutExpired:
            p.terminate()                   # lets CodexBar stop the Claude Code it started
            try: p.communicate(timeout=8)
            except subprocess.TimeoutExpired:
                os.killpg(p.pid, signal.SIGKILL)
                p.communicate()
            raise

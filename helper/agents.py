"""How much memory and processor Claude and Codex use, with everything they start (builds, tests, tools).

Shared by the Mac and Linux helpers. No dependencies.
"""
import os, re

NAMES = (("claude", "Claude"), ("codex", "Codex"))
# The Codex app is now part of ChatGPT.app. CodexBar only reads limits, so it and what it starts are left out.
OWNERS = ((re.compile(r"/CodexBar\.app/"), "none"),
          (re.compile(r"/claude\.app/|/\.local/share/claude/|/claude-code/|/claude$", re.I), "claude"),
          (re.compile(r"/ChatGPT\.app/|/Codex\.app/|/\.codex/|/Application Support/Codex/|/codex[^/]*$", re.I), "codex"))


def owner(exe):
    return next((who for rx, who in OWNERS if rx.search(exe or "")), None)


def is_session(exe, args):
    """A Claude Code session, not the desktop app, the remote control service or the Chrome connector."""
    code = re.search(r"/claude$|/claude/versions/[^/]+$", exe or "") and not re.search(r"/Claude\.app/", exe)
    return bool(code) and not {"remote-control", "--chrome-native-host", "--claude-in-chrome-mcp"} & set(args or ())


def usage(procs, cores, args_of):
    """procs: {pid: (ppid, exe, name, cpu in % of one core, rss)}. args_of(pid) gives the command line, asked only for Claude Code."""
    known = {}

    def whose(pid):
        path, who = [], None
        while pid in procs and pid not in known and pid not in path:
            path.append(pid)
            pid = procs[pid][0]
        who = known.get(pid)
        for p in reversed(path):
            who = known[p] = "none" if who == "none" else owner(procs[p][1]) or who     # the nearest one counts
        return who

    out = {k: {"id": k, "name": n, "cpu": 0.0, "rss": 0, "n": 0, "sessions": 0, "parts": {}} for k, n in NAMES}
    for pid, (_, exe, name, cpu, rss) in procs.items():
        a = out.get(whose(pid))
        if not a: continue
        a["cpu"] += cpu; a["rss"] += rss; a["n"] += 1
        if a["id"] == "claude" and is_session(exe, args_of(pid)): a["sessions"] += 1
        part = a["parts"].setdefault(name, {"name": name, "cpu": 0.0, "rss": 0, "n": 0})
        part["cpu"] += cpu; part["rss"] += rss; part["n"] += 1
    rows = [a for a in out.values() if a["n"]]
    for a in rows:
        a["cpu"] = round(min(100, a["cpu"] / max(1, cores)), 1)                         # of the whole computer
        a["parts"] = sorted(a["parts"].values(), key=lambda p: p["rss"], reverse=True)[:6]
        for p in a["parts"]: p["cpu"] = round(p["cpu"] / max(1, cores), 1)
    return rows

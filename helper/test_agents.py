"""Run with: venv/bin/python test_agents.py"""
from agents import owner, usage
H = "/Users/x/Library/Application Support/Claude/claude-code/a/claude.app/Contents/MacOS/claude"
CB = "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"
P = {1: (0, "/sbin/launchd", "launchd", 9, 9), 2: (1, "/Applications/Claude.app/Contents/MacOS/Claude", "Claude", 10, 100),
     3: (2, "/Applications/Claude.app/Contents/Helpers/disclaimer", "disclaimer", 0, 1), 4: (3, H, "claude", 20, 50),
     5: (4, "/bin/zsh", "zsh", 0, 1), 6: (5, "/usr/bin/xcodebuild", "xcodebuild", 300, 400),
     7: (1, "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex", 5, 30), 8: (7, "/bin/bash", "bash", 5, 2),
     9: (1, CB, "CodexBarCLI", 50, 50), 10: (9, "/Users/x/.local/bin/claude", "claude", 50, 50), 11: (10, "/usr/bin/node", "node", 50, 50),
     12: (1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "Chrome", 80, 800), 13: (14, "/a", "a", 1, 1), 14: (13, "/b", "b", 1, 1),
     15: (1, "/home/s/.local/share/claude/versions/2.1.353", "2.1.353", 0, 7), 16: (99, None, "gone", 1, 1), 17: (4, "/opt/homebrew/bin/codex", "codex", 0, 3)}
args = {4: ["claude"], 15: ["claude", "remote-control"]}
r = {a["id"]: a for a in usage(P, 10, lambda p: args.get(p, []))}
assert (r["claude"]["cpu"], r["claude"]["rss"], r["claude"]["n"], r["claude"]["sessions"]) == (33, 559, 6, 1), r["claude"]
assert (r["codex"]["cpu"], r["codex"]["rss"], r["codex"]["n"], r["codex"]["sessions"]) == (1, 35, 3, 0), r["codex"]
assert r["claude"]["parts"][0]["name"] == "xcodebuild" and r["claude"]["parts"][0]["cpu"] == 30
assert usage({1: P[1], 12: P[12]}, 4, lambda p: []) == []
assert owner("/Users/x/claude-notes/bin/tool") is None and owner("/home/s/.local/bin/claude") == "claude"
print("ok")

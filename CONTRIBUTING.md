# Contributing

Thanks for wanting to make Control Room better. Pull requests are welcome. For something big, open an issue first so we can agree on the idea before you spend time on it.

## Where things are

| Folder | What it is |
| --- | --- |
| `app/iOS` | The iPhone and iPad app (SwiftUI) |
| `app/Widgets` | Home Screen and Lock Screen widgets |
| `app/Mac` | The small menu bar app |
| `app/Shared` | The list of computers, pairing and the shape of the numbers |
| `helper` | The program on each computer: numbers, screens, terminal and pairing (Python) |

The app talks to the helper with a few addresses such as `/api/stats`. `app/Shared/Stats.swift` and `helper/macstats.py` or `helper/linuxstats.py` show what goes over the line.

## Before you open a pull request

- Run the tests listed in the [README](README.md#tests), and build the app for an iPhone and an iPad.
- Keep the helper free of new dependencies if you can. It uses only Python itself, plus psutil on a Mac.
- For changes to pairing, `server.py` or the installer, explain who could reach what before and after.
- Add a screenshot for anything you can see. Check that it shows no names or addresses of yours.
- Don't commit `Local.xcconfig`, `Local/Seed.json`, keys or settings files. `.gitignore` already leaves them out.

## Ideas

- Limits for several Claude or Codex accounts side by side
- More agents, such as Gemini CLI or Cursor
- A Windows helper
- An alert when an agent has stopped working or a computer runs out of memory
- An Android app

## Security problems

Please don't put the details of a security problem in a public issue. Open an issue that only says you found one, and we'll arrange a private way to talk.

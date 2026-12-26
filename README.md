# Control Room

See and control your Macs and Linux computers from your iPhone and iPad: how busy they are, their screens and a terminal. Everything stays inside your own [Tailscale](https://tailscale.com) network. There is no account to make and no server of ours in between.

- **Home** shows every computer at a glance: processor, memory, storage, temperature, network, uptime, battery and sleep.
- **Screens** open full screen with a trackpad, two-finger scrolling and a keyboard row with Command, Control and the rest.
- **Terminal** opens a real login on the computer.
- **AI Limits** shows how much of your Claude and Codex limits is used, when they reset and whether you're ahead of pace (needs [CodexBar](https://github.com/steipete/CodexBar) on a Mac).
- **Widgets** for the Home Screen and Lock Screen, and a small menu bar app for the Mac.

## What you need

- An iPhone or iPad with iOS 18 or newer, and a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) to build the app.
- Tailscale on the iPhone or iPad and on every computer, signed in to the same account.
- On the computers: a Mac with Apple's Command Line Tools, or Linux with Python 3.9 or newer and systemd.

## Build the app

1. Create `app/Config/Local.xcconfig` with your own team and app id:

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   APP_ID = com.yourname.ControlRoom
   ```

2. Make the project and open it:

   ```
   cd app
   xcodegen generate
   open ControlRoom.xcodeproj
   ```

3. Choose the ControlRoom scheme and your iPhone or iPad, then press Run.

With a free Apple account the app stops opening after 7 days, and you then run it from Xcode again.

## Add a computer

1. Install Tailscale on the computer and sign in.
2. In a terminal on that computer, from this folder:

   ```
   ./helper/install.sh
   ```

3. It ends by showing a QR code. In Control Room tap **+**, scan it and tap **Add**.

The first time, Tailscale may show a link for turning on HTTPS in your network. Open it, allow it, and run the command again.

**To see a Mac's screen**, turn on System Settings > General > Sharing > Screen Sharing. **To see a Linux screen**, run a VNC server and name its port, for example `./helper/install.sh --vnc 5901:Desktop`.

The same script updates an existing setup. These commands are in `~/.local/bin` on the computer. If your terminal can't find them, type the whole path, like `~/.local/bin/controlroom pair`:

| Command | What it does |
| --- | --- |
| `controlroom pair` | Shows a new QR code, for another iPhone or iPad |
| `controlroom devices` | Lists the devices that may use this computer |
| `controlroom remove <name>` | Removes one |
| `controlroom uninstall` | Removes the helper |

## How it stays private

- The helper listens only on the computer itself. `tailscale serve` publishes it over HTTPS inside your Tailscale network, never on the internet.
- It answers only devices you paired. The code in the QR is random, works for 10 minutes and is stored only as a hash. Pairing remembers the device's Tailscale address, so there is no password or key to leak.
- A screen or terminal still asks for the computer's own password.
- The app adds only addresses that end in `ts.net`, and always asks first.
- Anyone who can use your unlocked, paired iPhone or iPad can see the numbers. Remove a lost device in Tailscale and with `controlroom remove`.

## Settings file

`config.json` sits next to the installed helper (`~/Library/Application Support/ControlRoomHelper` on a Mac, `~/.local/share/control-room` on Linux). Restart the helper after changing it. Useful extras:

| Key | Example | What it does |
| --- | --- | --- |
| `name` | `"Studio"` | The name the app suggests |
| `services` | `["nginx", "my-agent"]` | Linux services to watch |
| `terminal` | `false` | Turns the terminal off |
| `own_screens` | `{"desktop": {"label": "Desktop", "port": 5901}}` | Linux screens |

### Alerts before a Mac falls asleep

These need a paid Apple developer account.

1. Make a push key (Apple Push Notifications service) on Apple's developer site and put `AuthKey_XXXXXXXXXX.p8` in the `apns` folder next to `config.json`.
2. Add `"push": {"team": "ABCDE12345", "topic": "com.yourname.ControlRoom"}` to `config.json` and restart the helper.
3. Add `APP_ENTITLEMENTS = iOS/ControlRoomPush.entitlements` to `app/Config/Local.xcconfig` and build the app again.

## Tests

```
cd helper
python3 test_pairing.py && python3 test_limits.py && python3 test_agents.py
```

`test_server.py` starts a temporary copy of the helper. On a Mac, run it with the installed helper's Python (`venv/bin/python`), which has psutil.

## License

[MIT](LICENSE). Parts by others are listed in [CREDITS.md](CREDITS.md).

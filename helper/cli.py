"""The `controlroom` command: pair a phone, list or remove paired devices."""
import json, os, shutil, sys, time
from urllib.parse import urlencode
import qr
from pairing import MINUTES, Pairing

CMD = "controlroom" if shutil.which("controlroom") else "~/.local/bin/controlroom"
ROOT = os.path.dirname(os.path.abspath(__file__))
HELP = """controlroom pair              show a QR code to add an iPhone or iPad
controlroom devices           list the devices that may use this computer
controlroom remove <name>     remove one
controlroom address           show this computer's Control Room address
controlroom uninstall         remove Control Room's helper from this computer"""


def config():
    with open(os.path.join(ROOT, "config.json")) as f: return json.load(f)


def pair(p):
    host = config()["host"]
    link = "controlroom://pair?" + urlencode({"h": host, "c": p.start()})
    known = {tuple(d["ips"]): d.get("added") for d in p.devices()}
    print("\nIn Control Room on your iPhone or iPad, tap + and scan this code:\n")
    print(qr.terminal(link))
    print(f"\nNo camera? Copy this link and paste it in the app instead:\n{link}\n")
    print(f"It works for {MINUTES} minutes and only on your own Tailscale network. Press Control-C when you're done.\n")
    end = time.time() + MINUTES * 60
    try:
        while time.time() < end and p.active():
            for d in p.devices():
                if known.get(tuple(d["ips"])) != d.get("added"):
                    known[tuple(d["ips"])] = d.get("added")
                    print(f"Added {d['name']}. Scan again with another device, or press Control-C.", flush=True)
            time.sleep(1)
        print(f"This code has expired or was replaced. For a new one, run: {CMD} pair")
    except KeyboardInterrupt: print()
    finally: p.stop()


def main(a):
    p, what = Pairing(ROOT), a[0] if a else "help"
    if what == "pair": pair(p)
    elif what == "devices":
        for d in p.devices(): print(d["name"], " ", time.strftime("added %Y-%m-%d", time.localtime(d.get("added", 0))))
        if not p.devices(): print(f"No devices yet. Run: {CMD} pair")
    elif what == "remove" and len(a) > 1:
        gone = p.remove(lambda d: d["name"].lower() == " ".join(a[1:]).lower())
        print("Removed " + ", ".join(gone) if gone else f"No device has that name. Run: {CMD} devices")
    elif what == "address": print("https://" + config()["host"])
    elif what == "uninstall": os.execv("/bin/bash", ["bash", os.path.join(ROOT, "uninstall.sh")])
    else: print(HELP)


if __name__ == "__main__": main(sys.argv[1:])

"""The secret the app sends to the server. Kept in this Mac's Keychain, never printed.

Usage: app_token.py new      make a new token and set it on the server (also how to rotate it)
       app_token.py phone <device id>    hand the token to the app on the iPhone
"""
import os, secrets, subprocess, sys
from db import REF

SERVICE, ACCOUNT = "asetest-app-token", "asetest"
BUNDLE = "com.petreluca.asetest"

def read():
    r = subprocess.run(["security", "find-generic-password", "-s", SERVICE, "-a", ACCOUNT, "-w"], capture_output=True, text=True)
    if r.returncode:
        raise SystemExit("No app token in the Keychain yet. Run: app_token.py new")
    return r.stdout.strip()

def new():
    token = secrets.token_hex(32)
    # Both go through stdin, so the token never shows up in the process list.
    r = subprocess.run(["supabase", "secrets", "set", "--env-file", "/dev/stdin", f"--remote={REF}", "--yes"],
                       input=f"APP_TOKEN={token}\n", capture_output=True, text=True)
    if r.returncode:
        raise SystemExit("Setting APP_TOKEN failed:\n" + (r.stdout + r.stderr).replace(token, "<token>"))
    subprocess.run(["security", "-i"], input=f"add-generic-password -U -s {SERVICE} -a {ACCOUNT} -w {token}\n",
                   text=True, check=True, capture_output=True)
    if read() != token:
        raise SystemExit("The token is on the server but wasn't saved in the Keychain. Run this again.")
    print("New app token set on the server and saved in the Keychain.")

def phone(device):
    # devicectl passes DEVICECTL_CHILD_* on to the app, which saves the token in its own Keychain.
    r = subprocess.run(["xcrun", "devicectl", "device", "process", "launch", "--terminate-existing", "--device", device, BUNDLE],
                       env={**os.environ, "DEVICECTL_CHILD_APP_TOKEN": read()}, capture_output=True, text=True)
    if r.returncode:
        raise SystemExit("Launching the app failed (is the iPhone unlocked?):\n" + (r.stdout + r.stderr).replace(read(), "<token>"))
    print("App launched with the token.")

if __name__ == "__main__":
    if sys.argv[1:] == ["new"]:
        new()
    elif sys.argv[1:2] == ["phone"] and len(sys.argv) == 3:
        phone(sys.argv[2])
    else:
        raise SystemExit(__doc__)

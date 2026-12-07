# Pen recon / jailbreak toolkit

The goal: get a raw video URL out of the pen so the iOS app can read frames
directly, instead of being stuck inside the vendor's `weihome` app. Work the
steps in order — most cheap cams are cracked at step 1 or 2 and you never
touch firmware.

> Only run these against your own pen, on your own network.

## 0. Prep (one time)

```bash
brew install nmap ffmpeg      # macOS
chmod +x recon.sh
```

## 1. Connect to the pen

Power it on and connect per the manual. It's one of two modes:

- **AP mode** — the pen makes its own Wi-Fi (`Cam-xxxx` / `CLOUDCAM_xxxx`).
  Join it from your Mac. The pen is usually the gateway, e.g. `192.168.1.1`.
- **Station mode** — the pen joins your router. Find its IP in the router's
  client list.

## 2. Recon

```bash
./recon.sh                 # scans your Wi-Fi gateway automatically
# or: ./recon.sh 192.168.1.1
```

Read which ports are open:

| Port        | Meaning                           | What it means for you                 |
|-------------|-----------------------------------|---------------------------------------|
| 554         | RTSP                              | Best case — point VLC/ffmpeg at it    |
| 80 / 8080   | HTTP                              | Open in a browser; look for MJPEG     |
| 23 / 2323   | telnet                            | Try `default_creds.txt`               |
| 6666 / 8000+| likely vendor P2P                 | Closed; app or firmware route needed  |

## 3. Find the stream URL

```bash
python3 probe_streams.py 192.168.1.1
```

It tries every common MJPEG / snapshot / RTSP path and saves any working
frame as `frame_*.jpg`. **A confirmed URL is the finish line** — paste it into
`ASETest/Config.swift` → `defaultStreamURL` and the app works.

Also just open `http://<ip>/` in a browser and look around; some of these
expose a snapshot like `/tmpfs/auto.jpg` you can refresh.

## 4. If nothing's open: identify the chipset

The stream is probably closed P2P. Figure out the chip so you know which hack
applies:

1. Pull the app:
   ```bash
   # from an Android phone with the app installed, or an APK mirror
   adb shell pm path com.rtp2p.weihome
   adb pull <that path> weihome.apk
   ```
2. Look inside:
   ```bash
   unzip -o weihome.apk -d weihome_apk
   strings weihome_apk/lib/armeabi*/*.so | grep -iE "anyka|ingenic|t31|hi351|xiongmai|gm81|jieli|ppcs|cs2|shix"
   ```
   - `anyka` / `ingenic` / `t31` → community toolchains exist, telnet often open
   - `xiongmai` → notoriously open, hardcoded creds, known RTSP paths
   - `ppcs` / `cs2` / `shix` → the P2P SDK; look for existing reimplementations

## 5. telnet / firmware (last resort)

If port 23/2323 is open, try `default_creds.txt`. A root shell lets you start
a stream daemon or copy frames out directly. Flashing custom firmware (to add
a real RTSP/ONVIF server) is the heaviest option and can brick the pen — only
do it with a known-good build for the exact chip.

## Fallback that always works

If the stream stays locked, run `weihome` in an Android emulator (or a phone
via `scrcpy`), screen-capture the live view, and feed those frames to the app.
Ugly, but unblocked.

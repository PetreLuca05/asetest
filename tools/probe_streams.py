#!/usr/bin/env python3
"""
probe_streams.py  --  find the pen camera's live stream.

Once you know the pen's IP (run recon.sh first, or check your router /
the phone's Wi-Fi gateway), this tries every common MJPEG / snapshot /
RTSP URL used by cheap "weihome" / rtp2p-family cameras and tells you
which ones actually return video. A working URL goes straight into the
iOS app's Config.swift.

Usage:
    python3 probe_streams.py 192.168.1.1
    python3 probe_streams.py 192.168.1.1 --user admin --pass admin

HTTP probing needs nothing extra. RTSP probing uses ffmpeg if it's
installed (brew install ffmpeg) — it grabs one frame to confirm.
Any confirmed frame is saved as frame_<n>.jpg in the current folder.
"""

import argparse
import shutil
import subprocess
import sys
import urllib.request
import urllib.error

# ---- candidate paths seen across these budget chipsets -------------------

HTTP_PATHS = [
    "/video.mjpg",
    "/videostream.cgi",
    "/mjpg/video.mjpg",
    "/?action=stream",            # mjpg-streamer
    "/live",
    "/live.mjpg",
    "/stream",
    "/goform/stream",
    "/cgi-bin/hi3510/mjpegstream.cgi?-chn=1",
]

SNAPSHOT_PATHS = [
    "/tmpfs/auto.jpg",
    "/snapshot.cgi",
    "/snap.jpg",
    "/image.jpg",
    "/jpg/image.jpg",
    "/cgi-bin/snapshot.cgi",
    "/cgi-bin/hi3510/snap.cgi?&-getstream",
]

RTSP_PATHS = [
    "/",
    "/live/ch00_0",
    "/live/ch0",
    "/live/0",
    "/11",
    "/12",
    "/stream1",
    "/stream0",
    "/video.h264",
    "/ch0_0.h264",
    "/onvif1",
    "/h264",
    "/0",
]

TIMEOUT = 4
saved = 0


def auth_prefix(user, pw):
    return f"{user}:{pw}@" if user else ""


def looks_like_jpeg(chunk: bytes) -> bool:
    return chunk[:2] == b"\xff\xd8"


def probe_http(ip, user, pw):
    global saved
    base = f"http://{auth_prefix(user, pw)}{ip}"
    print("\n== HTTP snapshots ==")
    for p in SNAPSHOT_PATHS:
        url = base + p
        try:
            with urllib.request.urlopen(url, timeout=TIMEOUT) as r:
                data = r.read(4096)
                if looks_like_jpeg(data):
                    print(f"  [JPEG]  {url}")
                    _save(url, single=True)
                else:
                    ct = r.headers.get("Content-Type", "?")
                    print(f"  [{r.status} {ct}]  {url}")
        except urllib.error.HTTPError as e:
            print(f"  [{e.code}]  {url}")
        except Exception:
            pass

    print("\n== HTTP MJPEG streams ==")
    for p in HTTP_PATHS:
        url = base + p
        try:
            with urllib.request.urlopen(url, timeout=TIMEOUT) as r:
                ct = r.headers.get("Content-Type", "")
                head = r.read(4096)
                if "multipart" in ct or looks_like_jpeg(head) or "mjpeg" in ct.lower():
                    print(f"  [MJPEG]  {url}   (Content-Type: {ct})")
                else:
                    print(f"  [{r.status} {ct}]  {url}")
        except urllib.error.HTTPError as e:
            print(f"  [{e.code}]  {url}")
        except Exception:
            pass


def probe_rtsp(ip, user, pw):
    global saved
    if not shutil.which("ffmpeg"):
        print("\n== RTSP == (skipped: install ffmpeg to test — brew install ffmpeg)")
        print("   Candidate URLs to try manually in VLC:")
        for p in RTSP_PATHS:
            print(f"     rtsp://{auth_prefix(user, pw)}{ip}:554{p}")
        return
    print("\n== RTSP (grabbing 1 frame each with ffmpeg) ==")
    for p in RTSP_PATHS:
        url = f"rtsp://{auth_prefix(user, pw)}{ip}:554{p}"
        out = f"frame_rtsp_{saved}.jpg"
        cmd = ["ffmpeg", "-rtsp_transport", "tcp", "-y", "-i", url,
               "-frames:v", "1", "-loglevel", "error", out]
        try:
            r = subprocess.run(cmd, timeout=TIMEOUT + 4,
                               capture_output=True)
            if r.returncode == 0:
                print(f"  [OK -> {out}]  {url}")
                saved += 1
            else:
                print(f"  [fail]  {url}")
        except subprocess.TimeoutExpired:
            print(f"  [timeout]  {url}")
        except Exception:
            print(f"  [err]  {url}")


def _save(url, single=False):
    global saved
    out = f"frame_{saved}.jpg"
    try:
        with urllib.request.urlopen(url, timeout=TIMEOUT) as r:
            with open(out, "wb") as f:
                f.write(r.read(2_000_000))
        print(f"          saved {out}")
        saved += 1
    except Exception:
        pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ip", help="pen camera IP, e.g. 192.168.1.1")
    ap.add_argument("--user", default="", help="username if the cam needs one")
    ap.add_argument("--pass", dest="pw", default="", help="password")
    a = ap.parse_args()
    print(f"Probing {a.ip} …  (confirmed frames are saved as frame_*.jpg)")
    probe_http(a.ip, a.user, a.pw)
    probe_rtsp(a.ip, a.user, a.pw)
    print("\nDone. Put any confirmed URL into ASETest/Config.swift -> defaultStreamURL")


if __name__ == "__main__":
    main()

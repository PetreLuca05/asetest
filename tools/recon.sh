#!/usr/bin/env bash
# recon.sh -- first look at the pen the day it arrives.
#
# What it does:
#   1. Shows your current Wi-Fi gateway (often the pen itself in AP mode).
#   2. Full TCP port scan + service/version detection with nmap.
#   3. Flags the ports that matter: 554 (RTSP), 80/8080 (HTTP/MJPEG),
#      23/2323 (telnet), and common vendor P2P ports.
#
# Needs nmap:  brew install nmap
#
# Usage:
#   ./recon.sh                # scans your Wi-Fi gateway automatically
#   ./recon.sh 192.168.1.1    # scan a specific IP

set -u

IP="${1:-}"

if [ -z "$IP" ]; then
  # macOS: find the default gateway of the active interface
  IP="$(route -n get default 2>/dev/null | awk '/gateway/{print $2}')"
  if [ -z "$IP" ]; then
    echo "Could not auto-detect gateway. Pass the pen IP explicitly:"
    echo "  ./recon.sh 192.168.1.1"
    exit 1
  fi
  echo "No IP given — using Wi-Fi gateway: $IP"
  echo "(If the pen is in AP mode and you're joined to its Wi-Fi, this is the pen.)"
fi

if ! command -v nmap >/dev/null 2>&1; then
  echo "nmap not found. Install it:  brew install nmap"
  exit 1
fi

echo
echo "=== Full TCP scan of $IP (this takes a minute) ==="
nmap -p- -sV -T4 --open "$IP"

echo
echo "=== Ports that matter for streaming ==="
echo "  554        -> RTSP     (best case: point VLC/ffmpeg at it)"
echo "  80 / 8080  -> HTTP     (open in a browser; look for MJPEG/snapshot)"
echo "  23 / 2323  -> telnet   (try default creds, see default_creds.txt)"
echo "  6666 / 8000+ -> likely vendor P2P (closed; may need the app)"
echo
echo "Next: python3 probe_streams.py $IP"

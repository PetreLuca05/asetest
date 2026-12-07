# asetest

iPhone app that shows a **live feed from a Wi-Fi pen camera** and sends frames
to the **Claude API** to read/understand what the camera sees. Built in SwiftUI.

## Three tabs

1. **Live** — the pen's live video full-screen with an on-screen **Capture**
   button. Tap it → the current frame goes to Claude.
2. **Volume** — a **status bar** at the top (Waiting for picture → Reading
   picture → Response ready) and capture is triggered by a **hardware volume
   button** (iOS 17.2+, via `AVCaptureEventInteraction`; works while the app is
   foreground with the screen on).
3. **History** — every capture, **foldered by day** (Today / Yesterday / date)
   as collapsible native `DisclosureGroup`s in a `List`. Tap any shot to reopen
   its answer.

Claude's answer opens as a **native full-screen view** (`.fullScreenCover` with
a `NavigationStack` + Done button), not a floating card.

No system prompt is sent — just the image. Claude answers about the picture.

## How it works in real life

```
pen ──(its own Wi-Fi)──> iPhone ──(4G)──> Claude API ──> answer in the app
```

Join the pen's Wi-Fi for the video; iOS keeps 4G alive for the internet, so
the Claude calls go out over cellular automatically. Keep **Wi-Fi Assist** on
(Settings → Cellular).

## Setup

1. Open `ASETest.xcodeproj` in Xcode (15.2+).
2. Select the **ASETest** target → Signing & Capabilities → pick your team.
   Change the bundle id if `com.petreluca.asetest` is taken.
3. Open `ASETest/Config.swift` and set:
   - `anthropicAPIKey` — your `sk-ant-...` key (fine for a personal build;
     move it behind a Cloudflare Worker before sharing the app).
   - `defaultStreamURL` — the pen's stream URL, found with the recon toolkit.
4. Run on a real iPhone (volume-button capture doesn't work in the Simulator).

> If `xcodegen` is your thing, `project.yml` regenerates the project cleanly.

## Getting the pen's stream URL

You don't have it yet — the pen streams inside the `weihome` app and the URL
isn't published. The `tools/` folder finds it:

```bash
cd tools
./recon.sh                     # port-scan the pen
python3 probe_streams.py <ip>  # find the MJPEG/RTSP URL
```

See `tools/README.md` for the full playbook. The app assumes **MJPEG** (the
most common case); if recon shows **RTSP**, swap the video layer:
`MJPEGStream`/`MJPEGView` → a `MobileVLCKit` player that snapshots frames.
Nothing else changes.

## Files

```
ASETest/
  ASETestApp.swift        app entry
  RootView.swift          the 3-tab shell + full-screen result cover
  LiveView.swift          tab 1: feed + capture button
  VolumeView.swift        tab 2: status bar + volume trigger
  HistoryView.swift       tab 3: captures foldered by day (List/DisclosureGroup)
  ResultView.swift        full-screen answer (fullScreenCover content)
  Capture.swift           Capture + HistoryGroup models
  MJPEGStream.swift       MJPEG-over-HTTP reader -> UIImage
  MJPEGView.swift         renders the feed
  CaptureViewModel.swift  status machine, capture flow, history
  VolumeButtonCapture.swift  hardware volume button -> capture
  ClaudeClient.swift      sends a frame to Claude (no system prompt)
  Config.swift            API key, pen URL, model
tools/                    recon / jailbreak scripts
```

## Status & limits

- Volume capture needs iOS 17.2+ and the app in the foreground.
- MJPEG assumed; RTSP needs the one-file swap above.
- Closed-P2P pens fall back to screen-capturing `weihome` (see tools/README).

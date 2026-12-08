# asetest

iPhone app that checks tests against class material. It photographs a test sheet
(Wi-Fi pen camera or phone camera) or takes one from the gallery, and a small
Supabase server asks the **Claude API**, using the converted class PDFs. SwiftUI.

## Tabs

1. **Pen** — the pen's live video. Take pictures with a **volume button** or the
   shutter in the bottom **pill**, which also shows the status. **Send** sends them.
2. **Phone** — try the app without the pen: take a picture with the phone camera
   or upload up to 10 from the gallery. Lens buttons, pinch to zoom, tap to
   focus, hold to lock focus/exposure, drag up/down after a tap for brightness.
   Camera Control works too (iOS 18+, iPhone 16 and later).
3. **Chats** — every picture and its answers, kept on the phone and **foldered
   by day**. Tap any shot to reopen its answer.
4. **Controls** — reading the answers aloud: question, speed, pause between words,
   volume, play/pause.
5. **Memory** — what to check against. **Cloud**: the classes on the server by year and
   semester, whole or one part, with their PDFs to read. **This iPhone**: the PDFs added
   on the phone; their text is sent with the pictures and not kept on the server. Also
   how long Claude keeps the material ready (5 minutes or 1 hour).

The answers open full screen as soon as a picture is sent and fill in as they
arrive: question, answer, then "95% - confidence" and where it comes from
(material, general knowledge or web). Tap an answer for its file, page and quote.
"Verified" means the server found the quote on that page.

**+** on the answers adds more pictures to the same conversation, from the pen, the phone
camera or the gallery. Only the new pictures are sent, as a check of their own, and their
answers appear below the earlier ones. Each group of pictures has its own Retry.

Opening the gallery or the phone camera, or the pen sending its first video, already
loads the selected part of a class into Claude's cache, so that wait overlaps with taking the
picture. The load is billed even if no picture is sent, and is skipped if the same
part was loaded in the last few minutes. There are at most 15 of these early loads
a day (`EarlyLoads.dailyLimit`). Whole classes, parts over 100,000 tokens
and PDFs on the phone are never loaded early, and opening the app alone never loads anything.

Up to 10 pictures go out together as one check, in order. With several, the Send button
shows a rough cost. The phone counts the questions first, for free: with more than about
50 nothing is sent, and the app says how to split them. The server also stops at 60.

Answers are read aloud in Romanian from the first one on, in order, while the others still
arrive. The **sound button** (on Pen and Phone next to the selected class, and in a chat
next to Previous) turns the voice on or off, and the choice is kept when the app is closed.
While it is off, Next and Previous only move the highlight. Closing a chat stops the voice. The only
other sound is a beep when Volume is changed on the Controls tab (`Cue.swift`). The words being read fill with colour on screen. **Test** on the Controls tab runs
the whole flow with a sample sheet and built-in answers: free, and not kept in Chats.

The hardware buttons only do this:

| Button | Does |
|---|---|
| Volume up or down, on Pen and Phone | takes a picture |
| Camera Control, on Phone | takes a picture |
| Volume up / down, on the answers and Controls | next / previous question |
| Action button | next question |

For dictation there are slow speeds (1 to 3 of 13) and a pause between words (0 to 13),
which is longer after longer words: `SpeechPlayer.wait`.

Action button setup: iPhone Settings → Action Button → Shortcut → this app → "Next
question". The buttons and the voice work only with the app open and the screen on.

Gallery uploads are practice tests: every question gets answered, and questions the
material doesn't cover go to general knowledge or web search. Camera pictures (pen
or phone) only mark answers already given; blank questions stay blank.

Leaving the app or locking the phone doesn't stop a check: iOS gives it about half a
minute to finish. All sound stops when the app is left, and it never sends notifications.
If the time runs out or the app is closed, Chats shows the check as
interrupted with a Retry button. Nothing is ever resent automatically, because every
try is charged. The screen stays on during a check. If the material has to be loaded
first, the check can take longer than iOS allows in the background (32 s was measured
for all chapters), so the answer screen says to keep the app open. It
says the same for several pictures, or 14 or more counted questions. The cameras stop in
the background and reconnect on return.

## How it works in real life

```
pen ──(its own Wi-Fi)──> iPhone ──(4G)──> server ──> Claude API
```

Join the pen's Wi-Fi for the video; iOS keeps 4G alive for the internet, so
the server calls go out over cellular automatically. Keep **Wi-Fi Assist** on
(Settings → Cellular).

## Setup

1. Open `ASETest.xcodeproj` in Xcode (15.2+).
2. Select the **ASETest** target → Signing & Capabilities → pick your team.
   Change the bundle id if `com.petreluca.asetest` is taken.
3. In `ASETest/Config.swift`, set `defaultStreamURL` to the pen's stream URL, found
   with the recon toolkit.
4. Run on a real iPhone (volume-button capture doesn't work in the Simulator).

> If `xcodegen` is your thing, `project.yml` regenerates the project cleanly.

## Server

`supabase/functions/check` on the Supabase project `asetest`. It holds the Claude key
and the material. Secrets: `ANTHROPIC_API_KEY`, `APP_TOKEN`, and optionally
`HOURLY_LIMIT` (30), `ANSWER_MODEL`, `WEB_TIMEOUT_SECONDS` (30), `CHECK_MODE`.

A check is split between three requests to Claude, each answering every third question.
The first one loads the material and the others start once it is loaded, so loading is
paid once. To go back to a single request, without a new app:
`supabase secrets set CHECK_MODE=old --remote=nltuajbkxxyinepzotwi`
(and `supabase secrets unset CHECK_MODE --remote=nltuajbkxxyinepzotwi` to undo it).

```bash
(cd supabase/functions/check && deno test --allow-all)  # fake Claude, free
python3 tools/server/app_token.py new                # make or rotate the app token
python3 tools/server/app_token.py phone <device id>  # hand it to the app
python3 tools/server/library.py <classes> <work folder>         # show what would be uploaded
python3 tools/server/library.py <classes> <work folder> upload  # add or replace material
```

`library.py` takes the folders as the university's site names them and works out year,
semester and class. It needs LibreOffice for Office files. The text comes from
`tools/ingest/extract.swift` (free, on the Mac). Books and magazines are separate parts,
used only when chosen. The PDFs go to the private bucket `pdfs`. Formulas and diagrams get
better with `tools/ingest/render.swift` and `convert.py` (paid, needs `ANTHROPIC_API_KEY`
in the environment): put the results in `<work folder>/markdown` and upload again.
`tools/eval/server.py` runs the 30 test questions through the server (paid).
`tools/eval/speed.py` compares the server's modes on the same sheets (paid).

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
  RootView.swift          the tab shell + full-screen result cover
  LiveView.swift          tab 1: pen feed, volume trigger, pill
  DebugView.swift         tab 2: phone camera + gallery upload
  HistoryView.swift       tab 3: captures foldered by day (List/DisclosureGroup)
  ResultView.swift        full-screen answer (fullScreenCover content)
  ControlsView.swift      tab 4: how answers are read, and the bar under the answers
  SpeechPlayer.swift      reads the answers
  Cue.swift               the beep when Volume is changed
  SampleCheck.swift       the free Test on the Controls tab
  ReadingText.swift       text that fills with colour while it is read
  SpeechButtons.swift     next and previous question by button
  AnswerItem.swift        one question, answer, confidence and source
  ImagePreview.swift      full-screen picture with zoom and panning
  CheckEstimate.swift     counts questions, estimates cost and length
  MemoryView.swift        tab 5: cloud classes and their PDFs, or PDFs on the phone
  MemoryStore.swift       PDFs on the phone and their text
  Capture.swift           Capture + HistoryGroup models, saved history
  MJPEGStream.swift       MJPEG-over-HTTP reader -> UIImage
  MJPEGView.swift         renders the pen feed
  PhoneCamera.swift       iPhone back camera -> UIImage
  PhoneCameraView.swift   phone feed, focus gestures, lens buttons
  CameraControls.swift    zoom, focus, exposure
  CaptureViewModel.swift  status machine, capture flow, history
  VolumeButtonCapture.swift  volume buttons and Camera Control clicks
  Background.swift        background time, camera pausing
  ServerClient.swift      talks to the server, app token in the Keychain
  Config.swift            server and pen URLs
tools/                    recon / jailbreak scripts
```

## Status & limits

- Volume capture needs the app in the foreground.
- MJPEG assumed; RTSP needs the one-file swap above.
- Closed-P2P pens fall back to screen-capturing `weihome` (see tools/README).

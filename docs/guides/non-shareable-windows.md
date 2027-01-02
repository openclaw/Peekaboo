---
summary: 'Capturing windows that hide from ScreenCaptureKit with --allow-display-fallback'
read_when:
  - 'peekaboo see --window-id fails with kCGWindowSharingState = 0 or -3811'
  - 'deciding whether to use --allow-display-fallback'
  - 'writing agent instructions for screenshotting non-shareable windows'
---

# Capturing non-shareable windows

Some apps hide their windows from screen capture (for example a logged-in WeChat main window). macOS reports these windows with `kCGWindowSharingState = 0`, and ScreenCaptureKit answers with `SCStreamErrorDomain -3811 "failed to start stream"`.

## What happens by default

`peekaboo see --window-id <id>` still captures **only that window**. If the window is not shareable, the command fails with a clear error instead of returning an image:

```text
Capture failed: Window 2915 is not shareable (kCGWindowSharingState = 0), so ScreenCaptureKit
cannot capture only this window. To capture the screen area where the window is shown, run:
peekaboo see --window-id 2915 --no-elements --allow-display-fallback. That area capture
includes whatever is visible there, including other apps' windows that overlap it, and
requires the window to fit on one display.
```

Nothing is written to disk and no snapshot is published. This is the default for every capture and for agents that do not opt in.

## Opt-in: capture the screen area instead

```sh
# 1. Find the window id
peekaboo window list --json

# 2. Capture the screen area where the window sits (pixel-only)
peekaboo see --window-id 2915 --no-elements --allow-display-fallback --path window.png

# Stream raw PNG bytes instead of a file
peekaboo see --window-id 2915 --allow-display-fallback --path -
```

The flag is **off by default**. It only changes the request when **all** of the following are true:

| Requirement | Notes |
| --- | --- |
| `--allow-display-fallback` is passed | No other command or agent path enables it implicitly. |
| `--window-id <id>` is the only target selector | Do not combine with `--app`, `--pid`, `--window-title`, or `--window-index`. |
| Pixel-only request | Pass `--no-elements` or `--path -`. Do not pass `--tree`, `--no-screenshot`, `--annotate`, `--ocr`, or `--fresh`. |
| No ROI or other capture mode | Do not pass `--roi`, `--screen-index`, or `--menubar`; `--mode` must be absent or `window`. |
| Window is non-shareable | `kCGWindowSharingState` must be 0 in the current window list. |
| Window fits one display | The window frame must be fully inside a single active display. |

If any requirement is not met, the flag does nothing and the normal diagnostic error is returned. A shareable window is always captured as a normal window capture, even when the flag is present.

## What you get

- The request becomes an ordinary **area** capture of the window's bounds (the same as `peekaboo see --region x,y,w,h`).
- Output is labeled as an area capture: JSON has `item_label: "area"` and metadata mode `area`. It is **not** labeled as the window and does not publish a window identity receipt.
- The image shows the screen area at that moment: other apps' windows overlapping the area, the desktop, or the menu bar can appear. Peekaboo logs a warning:

  ```text
  Window 2915 is not shareable; capturing its display region as an area capture (--allow-display-fallback). Overlapping windows may be visible.
  ```

- Requires Screen Recording permission on the capture host (local or Bridge daemon).

## Guidance for agents

1. Run the normal `peekaboo see --window-id <id>` request first (subject to your usual screenshot policy).
2. Only treat the `not shareable (kCGWindowSharingState = 0)` error as a cue to retry with `--allow-display-fallback`, and only for a pixel-only request that has no owner selector, no ROI, and no tree/OCR/annotation/fresh options.
3. Tell the user (or record in your step log) that the retry returns a **display-area screenshot** which may contain other apps' windows. Do not present it as a clean window-only capture.
4. Do not use the fallback when the screen content is sensitive and privacy matters: overlapped windows would be included in the image and in any analysis provider you send it to.
5. Prefer asking the app to allow sharing or capturing a normal shareable window when a window-only image is required.

## See also

- [`peekaboo see`](../commands/see.md) — full option reference.
- [Window screenshot "smart select"](../window-screenshot-smart-select.md) — how Peekaboo filters window metadata, including sharing state.

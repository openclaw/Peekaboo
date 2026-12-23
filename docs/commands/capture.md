---
summary: 'Capture live screens/windows or ingest video; adaptive frames + contact sheet'
read_when:
  - 'using peekaboo capture'
  - 'automating long-running visual captures'
---

# `peekaboo capture`

`peekaboo capture` has three subcommands:

- `capture live` — capture frames from a screen, window, or region.
- `capture action` — run a command while capturing the screen.
- `capture video` — create a capture from an existing video.

Each command produces a "capture": a set of screenshots, a `contact.png` file with thumbnails, and a [`metadata.json`](#metadatajson) with a summary of the capture. For `capture action`, an `action.json` is also written with details of the action performed.

When you use the default output location, `--autoclean` removes only expired, inactive sessions marked by Peekaboo. It leaves older unmarked sessions and unrelated files alone. Omit `--path` for a managed session. An explicit `--path` needs a nonblank directory and keeps the output outside automatic cleanup and skips cleanup of other sessions.

## `capture live`

`capture live` takes a series of screenshots of a screen, window, or region of the screen. It samples faster (`--active-fps`) while the image is changing and slower (`--idle-fps`) while it is still.

### Options

- **Target:** `--mode screen|window|frontmost|area`, `--screen-index`, `--app`, `--pid`, `--window-title`, `--window-index`, `--region x,y,width,height` (global coordinates). Select a window by title or by index. If a title matches more than one window, capture fails before it starts.
- **Focus:** `--capture-focus background|foreground|auto`. The default, `background`, captures without bringing the target to the front. `foreground` brings it to the front first.
- **Engine:** `--capture-engine auto|modern|sckit|classic|cg`, or the environment variable `PEEKABOO_CAPTURE_ENGINE`.
- **Timing:** `--duration` (at most `180s`; a bare number is in milliseconds), `--idle-fps`, `--active-fps`, `--threshold`, `--heartbeat`, `--quiet`.
- **Limits:** `--max-frames` (default 800), `--max-mb`.
- **Output:** `--highlight-changes`, `--resolution-cap` (default 1440), `--diff-strategy fast|quality`, `--diff-budget`, `--video-out <path>`.
- **Save location:** `--path <dir>` (default: a temporary `capture-sessions/capture-<uuid>` folder), `--autoclean <duration>` (default `7200s`).

Area coordinates, dimensions and far edges must fit signed 64-bit integers. Fractional points are supported.

For all three commands, `--resolution-cap` limits the longest edge in pixels. The value must be finite and fit a positive 32-bit video dimension (1 through 2147483647). Fractional values round down to whole pixels. Peekaboo checks the cap before focusing a window, starting a child command, or creating capture files.

### Which frames are saved

`--threshold` is the percentage of the image that must have changed since the previous frame for the new frame to be saved right away. A small change, such as a short text edit, may stay below the default threshold and then only appears in the next heartbeat frame (the periodic frame saved by `--heartbeat`). Lower the threshold to catch small changes, or set it to `0` to save every frame. If the captured window, region, or display changes size, Peekaboo cannot compare frames across the resize and saves the first frame at the new size.

`--idle-fps` must be between `0.1` and `5`. `--active-fps` must be between `0.5` and `15` and at least as high as `--idle-fps`.

### Capture engine and remote hosts

By default, capture goes through the Bridge route and uses the capture method that the selected host is configured with. If you set `--capture-engine` without `--bridge-socket`, capture runs on the machine where you run the command, and that machine needs screen-recording permission. If you set `--capture-engine` together with `--bridge-socket` (or `PEEKABOO_BRIDGE_SOCKET`), capture uses that engine on that host and fails if the host does not support it; Peekaboo does not fall back to local capture or another host. Use `--no-remote` to always capture locally. Combining an explicit socket with a local input-policy setting fails with `BRIDGE_UNAVAILABLE`: remove that setting to use the host, or add `--no-remote` to capture locally. See [capture engine selection](../engine.md).

## `metadata.json`

`stats` separates sampling from what was kept:

- `samplingDurationMs` covers the sampling loop; `totalDurationMs` also includes video finalization and the contact sheet.
- `captureAttempts`, `framesSampled`, `captureFailures` and `framesDiffFiltered` account for every frame; `decodeFailures` counts undecodable video samples.
- `sampledFps` is valid samples per second of sampling and `keptFps` is retained frames over the same interval. The `lowFps` warning compares the sampled rate, not the kept rate, with the requested rate.
- Older fields remain as aliases: `durationMs` is `totalDurationMs`, `fpsIdle` and `fpsActive` are the requested rates, `fpsEffective` is `keptFps`, and `framesDropped` sums capture failures, decode failures and diff-filtered frames.

`capture video` also records the requested sampling options and the effective FPS under `options.video`. Every saved frame and the contact sheet carry the SHA-256 of their PNG bytes, which Peekaboo re-checks before reporting success. MCP returns the same fields in snake_case.

## `capture action` flags
- Targeting/focus/cadence/caps/output: same as `capture live`, except `--duration` is replaced by `--duration-limit` (default `60s`, max `180s`; bare values are milliseconds).
- Action timing: `--pre-roll` (default `250ms`), `--post-roll` (default `500ms`), `--action-timeout` (defaults to the remaining duration after the startup gate, post-roll, and bounded process-group cleanup reserve).
- Command: pass the child command after `--`, e.g. `peekaboo capture action -- echo smoke`. This keeps child flags separate from Peekaboo options. Use `capture action -- echo --help` for a literal child help switch. With `--command echo --help`, Peekaboo prints its own help and leaves the child unstarted.

The command exits non-zero if the child command exits non-zero, times out, leaves a process-group descendant that Peekaboo cannot terminate, or the capture files are missing or fail validation. JSON output includes the child command exit code/stdout/stderr, the normal `CaptureResult`, artifact validation details, the canonical `outcome`, and the SHA-256 receipt for `action.json`. Command success is cross-checked against the child, validation, and manifest receipt; effect/dispatch/retry fields are derived from the canonical outcome. A released child reports dispatched-unverified evidence rather than claiming a verified partial desktop change. Failures before focus or child release report a canonical refused, retry-safe, not-dispatched outcome.

The child starts after the requested pre-roll while capture remains active, and capture continues through the full
post-roll. Positive post-roll also requires a valid image whose sampling began after the child completed; processing
an older frame does not satisfy that requirement. A slow earlier frame can extend sampling beyond the requested
post-roll boundary, within the existing duration, frame, and size caps. If a cap prevents the required sample, the
capture reports incomplete coverage. Zero post-roll retains immediate stopping after the child completes.
Suspended spawn and process-generation attribution consume the action timeout before `SIGCONT`; Peekaboo
reports the effective timeout after the outer capture and cleanup deadline caps it. The pre-roll race does not join the
long-running session task. A live capture deadline can also end an in-flight frame attempt, so one slow or
cancellation-insensitive capture call cannot defer the action until after the requested session duration.

Peekaboo starts the process-group leader suspended, captures and revalidates its exact process generation, installs signal
forwarding, clears inherited termination-signal masks, restores default SIGINT/SIGTERM dispositions, and only then
releases command code. If generation evidence is unavailable, no child code runs. Blocking
leader observation runs outside Swift's cooperative executor so concurrent actions cannot starve cancellation or timeout
work. Timeout and cancellation give the child a 500 ms TERM grace measured after signal dispatch, still capped by the
capture's absolute completion deadline. After the direct child exits Peekaboo gives remaining members a bounded TERM grace,
escalates to KILL, and verifies that the group is gone before post-roll completion, artifact validation, or manifest
publication. Startup, child timeout, TERM/KILL escalation, and descendant drain share the capture's one absolute
deadline; one blocking waiter owns escalation, and post-roll uses its recorded completion boundary so actor scheduling
does not create or discard capture time. No cleanup phase creates a fresh relative wait. A requested `--video-out` must be absent before the child can
run, and final publication still uses an exclusive no-replace operation to close the later race. `action.json` then binds
the command digest and argument count without persisting raw child arguments,
along with monotonic action offsets, separate focus/child receipts and their canonical aggregate when representable,
capture engines, selected execution route, an Apple-anchored signing identifier, trusted Team ID, live CDHash, source
commit, and exact process generation, plus the exact frame/contact/metadata/video bytes. `capture action` therefore
refuses raw, ad-hoc, unstamped, untrusted-team, or unsigned hosts instead of publishing incomplete provenance.
Retain the SHA-256 returned in CLI JSON with the manifest: the manifest is canonical and hash-bound to that result, but
it is not by itself an independently signed certification artifact.

New manifests include `timeline.sampleBoundary`, with canonical decimal-string nanosecond offsets from capture start
for action completion and the last valid sample's start. Validation checks their millisecond projections and requires
the sample to begin at or after action completion when positive post-roll is reported valid. Older version-1 manifests
remain readable as elapsed-time evidence but do not prove a post-action sample; consumers requiring that guarantee
must require `sampleBoundary` and verify the retained manifest SHA-256.

The manifest records `containmentScope: process_group`. This lifecycle boundary covers the launched group, including
ordinary background children, but it is not a hostile-process sandbox. A command that deliberately calls `setsid` or
moves descendants into another process group has escaped that contract; do not use such a command when process
containment is part of the evidence requirement. Retaining and checking the returned manifest SHA-256 detects later
artifact or manifest rewrites.

## `capture video` flags
- Required: positional `<input>` video path
- Sampling: `--sample-fps <fps>` (default 2) XOR `--every <duration>`
- Trim: `--start <duration>`, `--end <duration>`
- Diff: `--no-diff` (keep all sampled frames); otherwise uses diff/keep logic
- Caps/output: `--max-frames`, `--max-mb`, `--resolution-cap` (default 1440), `--diff-strategy`, `--diff-budget`, `--video-out`
- Paths: `--path`, `--autoclean`

Validation: video source rejects targeting/focus/cadence flags; live rejects sampling/trim/no-diff. Video runs may keep a single valid frame when no motion is detected (emits a `noMotion` warning) instead of failing. A partial decode run remains successful but reports `decodeFailures` and `videoDecodeFailure`; it is not mislabeled as no motion when decode loss leaves only one valid frame.

Live and video sessions require at least one valid image. Peekaboo fails before contact-sheet or metadata creation with `CAPTURE_NO_VALID_FRAMES` and the bounded capture/decode cause; cancellation, permanent capture failures, and file/video-writer errors keep their original error instead. Retry metadata follows actual dispatch: a read-only capture reports `mutation_dispatched: false` and `retry_safe: true`, while a released `capture action` child reports `mutation_dispatched: true`, `effect: unverifiable`, and `retry_safe: false`. A separately confirmed foreground-focus leaf remains visible in the composed outcome without turning the child's effect into a verified change.

An explicit `--path` may reuse an existing directory only when it contains no prior capture-owned `contact.png`, `metadata.json`, `action.json`, or `keep-*.png` artifacts. Choose a new directory when rerunning a capture instead of silently reusing stale output.

## Examples
```bash
# Live, change-aware capture of frontmost window for 45s
peekaboo capture live --duration 45s --idle-fps 1 --active-fps 8 --threshold 2.0

# Live, target specific screen, MP4 output
peekaboo capture live --mode screen --screen-index 1 --video-out /tmp/capture.mp4

# Live, record an explicit desktop region; --region also infers area mode
peekaboo capture live --region 100,120,640,360 --duration 10s

# Capture a command-driven flow with a hash-bound result, action manifest, and MP4
peekaboo capture action --duration-limit 10s --path /tmp/action-capture \
  --video-out /tmp/action.mp4 --json -- ./test-flow.sh --smoke

# Re-ingest the exact action MP4 with the positional video input
peekaboo capture video /tmp/action.mp4 --every 500ms --no-diff \
  --path /tmp/action-video-ingest --json

# Video ingest, sample 2 fps, trim first 5s
peekaboo capture video /path/to/demo.mov --sample-fps 2 --start 5s --video-out /tmp/demo.mp4

# Video ingest, keep all sampled frames at 500ms interval (no diff filtering)
peekaboo capture video /path/to/demo.mov --every 500ms --no-diff
```

## Design notes
- Live defaults: max duration 180s, `--max-frames` 800, resolution cap 1440, diff strategy `fast` unless `--diff-strategy quality` is set.
- Action capture uses the same live sampler and stops it after the child command and post-roll complete; pre-roll,
  child execution, and post-roll are all represented in the retained frame timeline.
- Background live capture of an exact PID/window reacquires a generation-pinned read lane for each frame. Unrelated app mutations can overlap, while a queued mutation for the captured process runs before the next frame. Screen, area, frontmost, unresolved, foreground, and focus-capable observations remain globally exclusive.
- Video ingest uses the same diff/keep logic as live; `--no-diff` keeps every sampled frame. `--max-frames` also bounds video sample attempts, 32 consecutive decode failures stop sampling early, and each decode has a five-second deadline that cancels pending generator work. Negative/zero sampling values and trim offsets are rejected, trim end is exclusive and capped to the asset duration, and the resolution cap must be positive and finite. The video decoder uses the same resolution cap as the saved frames, including the default of 1440 pixels. When no motion is detected without capture/decode loss, you may end up with a single kept frame plus a `noMotion` warning. Undecodable samples remain bounded warnings when later samples succeed; if every admitted sample is invalid, the command fails instead of returning an empty contact sheet.
- `--video-out` encodes kept frames as lossy H.264. Use the saved PNGs for exact pixel comparisons because decoded MP4 colors can vary slightly.
- MP4 output is transactional with session success: writer, frame, contact-sheet, metadata, or cancellation failures cancel the writer and remove its incomplete output. If removal itself fails, Peekaboo reports that cleanup failure alongside the primary capture error instead of silently leaving a corrupt artifact. Contact-sheet creation fails if any advertised source frame is unreadable instead of emitting blank cells with false sampled indexes.
- Core types: `CaptureScope/Options/Result` with a pluggable `CaptureFrameSource` (ScreenCapture for live, asynchronous AVAssetImageGenerator sampling for video). Optional MP4 is written by `VideoWriter` when `--video-out` is set.
- Quick smokes:
  - `peekaboo capture live --mode screen --duration 5s --active-fps 8 --threshold 0` → frames > 0, contact sheet exists.
  - `peekaboo capture video /path/demo.mov --sample-fps 2 --start 5s --video-out /tmp/demo.mp4` → ≥2 kept frames and MP4 written.

## Troubleshooting
- `capture video` reads local media and does not require Screen Recording, Accessibility, a Bridge host, or ScreenCaptureKit ownership. Permission and host troubleshooting below applies only to `capture live` and `capture action`.
- For live/action capture, verify Screen Recording + Accessibility permissions (`peekaboo permissions status`).
- In SSH, LaunchAgent, Codex, and other background launchd sessions, prefer a Bridge host with Screen Recording.
  Legacy screen/area capture now rejects wallpaper-only or redacted false-success frames instead of writing them as
  valid output. Use `--no-remote --capture-engine cg` only when the caller is in the active Aqua session and has TCC.
- Confirm your process with `peekaboo app list`, its exact window with `peekaboo window list`, and current UI with `peekaboo see` before rerunning.
- Re-run with `--json` or `--verbose` to surface detailed errors.

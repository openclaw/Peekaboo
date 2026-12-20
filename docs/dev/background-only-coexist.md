# Background-only control ("coexist" mode)

Goal: an agent (OpenClaw) drives mouse, keyboard and screenshots **without**
activating / raising the target app, without minimizing it, without moving the
real cursor, and without posting global keyboard or mouse events.

## Gaps observed today

1. `peekaboo see --pid <pid>` / app-scoped capture fails with
   `shareable window ... reason=window minimized` as soon as the app is not in
   front (ObservationTargetResolver -> WindowFiltering.disqualificationReason,
   mode `.capture` requires on-screen + not minimized). A window that is merely
   covered should still be capturable by window id.
2. `--foreground` paths call `NSRunningApplication.activate()` /
   `AXRaise`, warp the pointer and post global CGEvents (SyntheticInputDriver,
   FocusUtilities, UIAutomationService+ModifierClick). That steals focus, the
   cursor and the keyboard from the human.
3. Chromium / Electron apps (WeChat, 小码王学习中心) expose a thin AX tree and
   ignore background typed input, forcing foreground fallback.

## Design

### 1. Mode switch
- `PEEKABOO_BACKGROUND_ONLY=1` (env) and a config default; when on, every
  foreground request is refused with a typed error instead of being dispatched.
  No implicit fallback to foreground anywhere.

### 2. Screenshot (no activation, no minimize)
- For `.capture` mode, when a window is resolved by exact window id, do not
  require `isOnScreen` / `isMinimized == false`; fall back to
  `CGWindowListCreateImage(.optionIncludingWindow, windowID)`.
- Never call `activate`, `AXRaise` or `setMinimized(false)` as a side effect
  of observation.

### 3. Mouse without the cursor
- Element clicks: AXPress / AX actions (already background).
- Coordinate clicks: AX hit test (AXUIElementCopyElementAtPosition) -> AXPress;
  otherwise window-routed event to the exact window (no cursor move).
- Never `CGWarpMouseCursorPosition` in background-only mode.

### 4. Keyboard without the keyboard
- Prefer AX text-field focus + AXValue write, then window-targeted key events
  (`CGEventPostToPid` + window number) from a fresh snapshot receipt.
- Chromium/Electron: set `AXEnhancedUserInterface` on the app element before
  reading so the accessibility tree is populated; verify per app.

### 5. Human guard
- Track time since last human event via `CGEventSource.secondsSinceLastEventType`
  and ignore events stamped with Peekaboo's `eventSourceUserData`.
- If the human typed / clicked within N seconds, queue the agent action.

## Test plan
- Unit: WindowFiltering capture mode for covered windows; background-only guard
  refusal; event stamp filtering.
- Live: Safari window covered by another app -> `see --window-id` still returns
  a screenshot, cursor never moves; WeChat / 小码王 text field typed via AX
  without app being frontmost.

## Status (2026-12-20)

Implemented:

- `PEEKABOO_BACKGROUND_ONLY=1|true|yes|on` refuses foreground input before
  dispatch in `SyntheticInputDriver` (click/move/restoreCursor/pressHold/
  scroll/type/tapKey/hotkey), `GestureService` (swipe/drag/moveMouse),
  `HotkeyService.performSyntheticHotkey`, `TypeServiceSpecialKeyMapping.postKey`
  and `UIAutomationService+ModifierClick.prepareModifierClick`.
- `see --pid` falls back to obscured (non-visible) windows when no on-screen
  candidate passes the existing capture filter
  (`WindowFiltering.isRenderableIgnoringScreenVisibility`).
- Background coordinate clicks fall back to `WindowRoutedPointerDriver` when
  AX hit-test finds no pressable element.

Verified live: `PEEKABOO_BACKGROUND_ONLY=1 peekaboo move --at 10,10 --foreground`
and `peekaboo press cmd+c --foreground` both refuse; `peekaboo see --pid 56104`
captures the background 小码王 window (90 elements + screenshot) without
changing the frontmost app.

Background clicks (updated): Chromium exposes pressable container ancestors for
its custom-drawn widgets even when the hit leaf has no press action.
`BackgroundInputDriver.positionalClickTarget` now accepts an ancestor whose
role is excluded by `nonPressableContainerRoles` when it has `AXPress` and its
area is small (<= 20,000 pt^2). Verified live on 小码王: a background click
`--at 426,253 --snapshot <id> --pid 56104` switched the leaderboard tab from
周榜 to 月榜 without activating the app or moving the pointer. Full-page
containers are still rejected.

Background typing on Chromium/Electron (updated 2026-12-20):

- Chromium publishes a full AX tree only once `AXEnhancedUserInterface` is set
  (setting it on the app element works).
- Chromium web text controls do expose `AXTextArea` and report `AXValue` as
  settable, but `AXUIElementSetAttributeValue` is accepted (AX error 0) and
  ignored: readback stays empty. This is why `TextInputRoute.webKeyboard`
  refuses AX text editing for anything under an `AXWebArea`.
- Per-PID key events (`CGEventPostToPid`, unicode string) do reach Chromium's
  own focused web control while the app is in the background. Verified on the
  OpenClaw desktop app: posting unicode key events to its pid appended text to
  its `AXTextArea` chat input while Safari was frontmost, and
  `PEEKABOO_BACKGROUND_ONLY=1 peekaboo type --pid <pid> --accept-dispatched`
  did the same.
- `type --snapshot` / `press --snapshot` refused before dispatch with
  `FocusedElementReceiptError.noFocusedElement` because a background Chromium
  window reports no accessibility focused element. Both commands now fall back
  (shared `KeyboardDeliverySupport.processKeyboardFallback`) to a
  process-targeted keyboard target for the same process generation when
  `PEEKABOO_BACKGROUND_ONLY` is on and the refusal is exactly that missing
  focused element; `type` accepts the dispatched-unverified outcome in that
  case. Verified live: `PEEKABOO_BACKGROUND_ONLY=1 peekaboo type hi --snapshot
  <id>` on the OpenClaw window exited 0 and its input value became `hi`;
  `peekaboo press a --snapshot <id>` exited 0 and reported background delivery
  to the pid.
- Remaining limit: VS Code's canvas editor is not exposed as `AXTextArea` even
  with `--force-renderer-accessibility` + `editor.accessibilitySupport=on`, so
  the fallback still depends on the web content holding a real focused editable
  control (Chromium decides where per-PID keys land).

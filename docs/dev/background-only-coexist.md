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

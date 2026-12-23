---
summary: 'Drive application menus via peekaboo menu'
read_when:
  - 'navigating File/Edit/... menus without UI scripting'
  - 'listing menu trees to grab exact command paths for automation'
---

# `peekaboo menu`

`menu` controls classic macOS application menus. Application menu listing and clicking use Accessibility in the background by default, so inspecting or choosing a menu does not activate the target app. Use `--foreground` when a menu requires focus or a click targets a specific window. Status items belong to `peekaboo menubar`.

## Subcommands
| Subcommand | Purpose | Key options |
| --- | --- | --- |
| `click` | Activate an application menu item via `--item` (single-level) or `--path "File > Export > PDF"`. | Background delivery requires `--app` or `--pid`; `--foreground` explicitly permits the frontmost app fallback and focus options. Paths are normalized automatically if you accidentally pass a `'>'` string to `--item`. |
| `list` | Dump the menu tree for a specific app (optionally showing disabled items). | Same target flags as `click`, plus `--include-disabled`; remains background unless `--foreground` is explicit. |

## Checking a click

A changed Accessibility mark on the same menu item confirms an item state change (`confirmed_change`, exit 0).
Peekaboo checks the mark for up to 150 ms after pressing the item once. An accepted `AXPress` or a menu closing
alone cannot prove what the command did. For example, a command can create a window without changing its own mark.

If only dispatch is known, `menu click` exits 1. JSON retains the menu path and target receipt, with `success: false`,
`outcome.state: dispatched_unverified`, `retry_safe: false` and `requires_fresh_observation: true`.
Read the error and inspect the intended effect, such as a new window, **before clicking again**.
A nonzero exit after dispatch does not mean the command failed to run.

## Implementation notes
- Background clicks require `--app` or `--pid`. Clicks and foreground lists require an exact app name, exact bundle ID, or PID when specifying an app. Background read-only lists also accept partial names.
- Menu actions such as File > Close can affect the active document. To target a window with `--window-id`, `--window-title`, or `--window-index`, use `menu click --foreground` and leave automatic focus enabled. Background clicks and clicks with `--no-auto-focus` reject window selectors before dispatch. The JSON error reports `mutation_dispatched: false` and `retry_safe: true`.
- With automatic focus enabled, `--foreground` plans one process generation and exact preferred window before focus, then retains that authority through click or menu listing. Apps with no eligible window use generation-pinned activation only when no window selector was supplied. If a later list fails or returns a replacement process, the result preserves the prior focus mutation and exact receipt instead of claiming a retry-safe read failure. Focus options without `--foreground` are rejected.
- Any `--item` string that already contains `'>'` is automatically interpreted as a `--path` so agents don’t have to rewrite their inputs. The command even prints a note when this normalization occurs.
- `list` batches Accessibility reads for each menu node and falls back to individual reads when an app cannot return a complete batch. Disabled items are filtered after traversal unless you pass `--include-disabled`.
- Menu items without `AXTitle` can use plain or attributed text from `AXValue`; numeric and Boolean values are not treated as labels. Listing keeps an available title, while path matching also accepts the textual value. Duplicate matches still require a more specific, unambiguous target.
- Errors bubble up as typed `MenuError`s; JSON mode maps them to specific error codes (`MENU_ITEM_NOT_FOUND`, `MENU_BAR_NOT_FOUND`, etc.) so CI can distinguish between missing apps vs. absent menu items.

## Examples
```bash
# Click File > New Window in Safari
peekaboo menu click --app Safari --path "File > New Window"

# Intentionally use the current frontmost application's menu
peekaboo menu click --foreground --path "File > Close"

# Inspect the Finder menu tree, including disabled actions
peekaboo menu list --app Finder --include-disabled

# List or click status items through the dedicated menubar command
peekaboo menubar list --json
```

## Troubleshooting
- Verify Screen Recording + Accessibility permissions (`peekaboo permissions status`).
- Confirm your target with `peekaboo app list`, `peekaboo window list`, or `peekaboo see` before rerunning.
- Re-run with `--json` or `--verbose` to surface detailed errors.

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
| `click` | Activate an application menu item by name with `--item` or `--path "File > Export > PDF"`. | Background delivery requires `--app` or `--pid`; `--foreground` explicitly permits the frontmost app fallback and focus options. Paths are normalized automatically if you accidentally pass a `'>'` string to `--item`. |
| `list` | Dump the menu tree for a specific app (optionally showing disabled items). | Same target flags as `click`, plus `--include-disabled`; remains background unless `--foreground` is explicit. |

## Choosing a menu item

`peekaboo menu click --app TextEdit --item Open` finds `File > Open…` when there is no exact `Open`.
Peekaboo checks the whole menu tree for an exact title first. Only when none exists does it ignore
case, accents, accelerators, and ellipses. `Save As…` stays distinct from `Save`. If a menu scan hits
a limit, use the exact title or an explicit path. Peekaboo needs a complete scan to use a normalized name.

If several items match, Peekaboo refuses before opening a menu. Copy one of the suggested paths
into `--path`, keeping its spelling and punctuation. For example, `--path "File > Open…"` and
`--path "File > Open..."` pick different siblings. Each path component prefers an exact title.
Identical siblings cannot be distinguished by path. Select those manually.

## Checking a click

An accepted `menu click` exits 0, just like `click` and `press`. Read the outcome before sending more input.

| Result | Exit | JSON |
| --- | --- | --- |
| macOS accepted the press, but the effect is unknown | 0 | `success: true`, `effect: "unverifiable"`, `outcome.state: "dispatched_unverified"` |
| The same item's Accessibility mark changed | 0 | `success: true`, `effect: "confirmed"`, `outcome.state: "confirmed_change"` |
| A missing or disabled item, failed focus, refusal, or incomplete or uncertain delivery | Nonzero | `success: false` with an error and available dispatch evidence |

Peekaboo checks the mark for up to 150 ms after pressing the item once. Many commands have no mark.
For example, File > New can open a window without changing the menu item. An accepted `AXPress` or a menu
closing alone cannot prove the effect. In this case, `outcome.retry_safe` is `false` and
`outcome.requires_fresh_observation` is `true`. Check for the new window before clicking again.

If traversal opened a submenu before finding a missing or disabled item, the error retains that partial dispatch.

## Implementation notes
- Background clicks require `--app` or `--pid`. Clicks and foreground lists require an exact app name, exact bundle ID, or PID when specifying an app. Background read-only lists also accept partial names.
- Menu actions such as File > Close can affect the active document. To target a window with `--window-id`, `--window-title`, or `--window-index`, use `menu click --foreground` and leave automatic focus enabled. Background clicks and clicks with `--no-auto-focus` reject window selectors before dispatch. The JSON error reports `mutation_dispatched: false` and `retry_safe: true`.
- With automatic focus enabled, `--foreground` plans one process generation and exact preferred window before focus, then retains that authority through click or menu listing. Apps with no eligible window use generation-pinned activation only when no window selector was supplied. If a later list fails or returns a replacement process, the result preserves the prior focus mutation and exact receipt instead of claiming a retry-safe read failure. Focus options without `--foreground` are rejected.
- Any `--item` string that already contains `'>'` is automatically interpreted as a `--path` so agents don’t have to rewrite their inputs. The resolved path appears in the click result.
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

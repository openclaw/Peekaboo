---
summary: 'Capture annotated UI maps with peekaboo see'
read_when:
  - 'Collecting UI element IDs for automation'
  - 'Troubleshooting click/type targeting'
---

# `peekaboo see`

`peekaboo see` captures the current macOS UI, extracts accessibility metadata, and (optionally) saves annotated screenshots. CLI and agent flows rely on these UI maps to find fresh element IDs, bounds, labels, and snapshot IDs.

Observation is read-only with respect to focus: targeting a background app does not activate it or move its windows.

Pass `--fresh` to require an uncached Accessibility traversal for either a screenshot-backed observation or
`--tree --no-screenshot`. It is opt-in: ordinary observations retain the existing cache and performance behavior.
The request fails before publishing a usable snapshot if the host returns cached, unknown, or unacknowledged AX
evidence. Screenshot-backed remote freshness requires the additive `desktopObservationFreshAccessibilityTree`
host capability, independently of authenticated producer-bound snapshot support and enabled operations. A host
can advertise fresh AX yet fail another requirement; the refusal identifies the evaluated requirement, rather
than assuming fresh AX is missing or the binary is outdated. Explicit `--no-remote` selects caller-local
observation. There is no cached fallback.
Pixel-only modes (`--no-elements`, raw image stdout, `area`, and `multi`) and menu-bar capture reject `--fresh`.

Ordinary observations can reuse up to 16 accessibility trees per detection service for 1.5 seconds after
collection. If an automation action invalidates the cache during a read, the next observation collects a new
tree. A mutation reported later also rules out reuse if it happened at or after the start of the read.

JSON `used_cache` is `true` for a known AX cache hit and `false` for a known uncached AX traversal. An absent field
means the evidence is unknown or not applicable. Freshness does not mean completeness: truncated or partial trees
retain their existing warnings and targeting restrictions. Text-selection range readback remains limited to the
focused field; `--fresh` does not make unfocused ranges available.

Exact-window target-change failures may include `error.desktop_observation_target_change_diagnostic` in JSON.
Its value-free `classification` is `identity_unavailable`, `identity_mismatch`, `resolved_target_mismatch`,
`capture_receipt_mismatch`, or `unknown`; `phase` is `target_resolution`, `before_operation`, `after_capture`,
`after_operation`, or `unknown`. Only identity mismatches may include `changed_components`: a unique, ordered list
of `window_id`, `owner_pid`, `owner_process_generation`, `bounds`, or `unknown`. An omitted list means the components
were not determined. `passive_recovery` reports `attempted`, `attempt_count` (currently 0 or 1), and `final_status`
(`not_attempted`, `exhausted`, or `unknown`). Older hosts omit the field. These diagnostics do not change validation,
retry policy, error codes, or human-readable messages, and successful observations do not include them.

Disk-backed snapshot readback preserves the dialog and truncation information recorded by detection.
Replacing a raw screenshot clears this classification together with the old element map; storing another detection
replaces those values. Older stored records without these fields keep their existing defaults.

Pixels and Accessibility metadata are collected at different times, not as one atomic application-state snapshot.
During asynchronous UI updates, an image can still show the old value while AX already reports the new value.
Atomic snapshot publication binds the returned artifacts; it does not make their acquisition simultaneous. After
an unverified or indeterminate action, use [`verify`](verify.md) (or MCP `verify_state`) to check fresh target state,
then capture again if visual confirmation is needed. Do not replay the action to resolve conflicting observations.

Native Accessibility date values are exposed as ISO-8601 UTC timestamps with milliseconds, alongside existing string,
number and boolean control values. Nonfinite dates remain unavailable; titles and labels remain string-only.

The command's `--timeout` also bounds pixel-only observations (`--no-elements`, raw image stdout, area, and multi
capture), including snapshot reservation, capture, optional analysis, and failure cleanup. Multiple captures share
one budget rather than restarting it for each image. Timed-out work cannot later publish successful command output.
Abandoned attempts remove their generated raw-stdout files once preparation settles and start best-effort cleanup of
their own reserved snapshot; cleanup does not extend an expired deadline, and remote cleanup is not guaranteed after
the CLI exits. Caller-requested image paths are not removed. Host discovery precedes this command budget; synchronous
native calls cannot be preempted.

Timeout handling for plain observations, including AX-tree-only reads, does not advance the desktop mutation
watermark or borrow an enclosing mutation's barrier. Completing a successful read does not by itself invalidate its
fresh implicit snapshot. Other desktop mutations can still invalidate it. Explicit `--web-focus` and menu-opening
observations retain their mutation barriers, including until timed-out or cancelled native work finishes.

With implicit host discovery and the standard daemon path, `see` prefers the current CLI build's deterministic
build-scoped daemon and may auto-start it before considering a healthy Peekaboo.app host. This applies to pixel and
AX-tree-only forms because their snapshots and capability decisions are host-memory state. An explicit
`--bridge-socket`, a custom daemon socket, or `--no-remote` remains authoritative.

Frontmost screenshots retain the application identity observed at the start of the request and report the logical
`frontmost` capture mode, even when the capture engine uses that application's exact window. The captured process
generation, window ID, and bounds must still match before the result can be accepted by the Bridge.

Capture window metadata's `isMainWindow` is affirmative only when the captured window information already carries
main-state evidence for that exact window. Classic or ScreenCaptureKit visibility, capture selection, and window-list
position do not establish main state. Without that evidence, the existing `false` value means main state is not
established, not that the native window is definitively not main. Normalization preserves an already supplied value;
target resolution does not propagate missing inventory/AX main-state evidence into capture. This adds no Accessibility
polling or public metadata fields.

Exact `--window-id` resolution checks `AXWindows` first. If the requested window is missing, it reads the same
application's current `AXFocusedWindow` and `AXMainWindow`, accepting only a reference whose native window ID and
owning PID match. This also lets window inventory recognize windows exposed only through those attributes, as
can happen in Figma. Process-generation, bounds, and snapshot checks still apply; an unrelated focused window
cannot substitute for the requested window.

Every reusable snapshot is identified by a producer-generated reference with the exact form `ps1_` followed by 32
lowercase ASCII hexadecimal digits, for example `ps1_0123456789abcdef0123456789abcdef`. The 32-digit suffix contains
128 random bits. The selected local or Bridge producer reserves that reference before storing detection results or
screenshots; later store operations can update only a reference that producer already owns and cannot create one.

A later command that supplies a concrete reference finds its unique live authenticated producer before applying the
normal daemon/app host preferences. Explicit routing remains a hard boundary: `--bridge-socket` probes only that host,
and `--no-remote` checks only the local process. Either form refuses before action when its selected host does not own
the reference. Legacy timestamp IDs are never accepted as action references; [clean](clean.md) recognizes only their
strict on-disk shape for cache removal.

```bash
# Capture frontmost window, print JSON, and save an annotated PNG
peekaboo see --json --annotate --path /tmp/see.png

# Target a specific app or window title
peekaboo see --app "Google Chrome" --window-title "Login" --json --path /tmp/chrome-login.png

# Crop one exact window without activating it
peekaboo see --window-id 12345 --roi 100,80,500,300 --json --path /tmp/window-roi.png

# Add host-local Vision text when an app exposes a sparse or incomplete AX tree
peekaboo see --app Calendar --window-id 12345 --ocr --json --path /tmp/calendar.png

# Require a new AX traversal without capturing pixels
peekaboo see --app TextEdit --tree --no-screenshot --fresh --json
```

## When to use

- Before element-targeted commands such as `click` or `action` so you have fresh IDs, or before `type` so you have
  a fresh target snapshot.
- When debugging automation failures—`--json` includes raw bounds, labels, and snapshot IDs.
- To snapshot UI regressions (pass `--annotate` + `--path`).

## Key options

| Flag | Description |
| --- | --- |
| `--app`, `--window-title`, `--pid` | Limit capture to a known app/window/process. Use either `--app` or `--pid`; title requires one of them. |
| `--window-id <id>` | Observe one exact WindowServer window. Pair it with `--app` or `--pid` to require that owner. Use at most one of `--window-id`, `--window-title`, or `--window-index`. |
| `--allow-display-fallback` | Opt in for windows ScreenCaptureKit reports as non-shareable (`kCGWindowSharingState = 0`). With `--window-id` and a pixel-only request (`--no-elements` or `--path -`), captures the screen area at the window's bounds as an ordinary area capture. The result is labeled as an area capture and can include other apps' windows that overlap the area. The window must fit entirely on one display. Not applied with `--roi`, `--app`/`--pid` owner filters, `--tree`, `--annotate`, `--ocr`, `--fresh`, `--no-screenshot`, or `--analyze`; the window must be on screen. See [Capturing non-shareable windows](../guides/non-shareable-windows.md).
| `--roi x,y,width,height` | Crop an exact `--window-id` in window-local logical points. Produces a fresh snapshot with element detection; it cannot be combined with `--no-elements`, `--no-screenshot`, or `--path -`. |
| `--mode screen|window|frontmost|multi|area` | Override the target picker. `multi` captures every screen; `area` uses `--region`. |
| `--region x,y,width,height` | Capture a rectangular region (`area` mode is inferred). |
| `--format png|jpg` / `--retina` | Select the image encoding and native display scale. |
| `--capture-engine auto|modern|sckit|classic|cg` | Select the engine for this request on the chosen Bridge host. Explicit remote modern/classic selection requires `desktopObservationCaptureEngine`; every transported engine also requires the current `screenCaptureKitProcessOwnership` policy. Live pre-lease hosts/processes are refused during upgrades instead of creating an unrecorded second owner. `--no-remote --capture-engine modern` requests caller-local process-lifetime SCK ownership and refuses immediately if another Peekaboo process owns it; retry remotely, stop that exact owner generation, or explicitly choose classic. An explicit `--bridge-socket` never reroutes and must identify that exact owner for modern capture. |
| `--no-elements` | Skip element detection for the cheapest pixel path. An exact `--window-id` capture still returns an explicit-reference-only `snapshot_id` with a coordinate receipt for background clicks; it never replaces an earlier element map in implicit latest lookup. Remote receipt publication requires Bridge protocol 1.26 and fails with host-upgrade guidance before capture on older hosts. Ordinary screen, area, frontmost, multi, and app/PID-only pixel captures stay backward-compatible and do not return a receipt. |
| `--ocr` | Add Apple Vision text recognized on the selected runtime host to the AX element map. Requires screenshot-backed element detection and cannot be combined with `--no-elements`, `--no-screenshot`, `--path -`, `area`, or `multi`. |
| `--fresh` | Require uncached Accessibility evidence for screenshot-backed or AX-only observations. Defaults to false; rejects pixel-only and menu-bar capture. |
| `--tree` | Print the accessibility text tree. For an explicit WindowServer ID with no matching AX window, tree-only read-only observation may return application-scoped partial semantics instead of relabeling another window as the requested target. |
| `--no-screenshot` | Skip pixel capture; requires `--tree` and rejects `--capture-engine` because no backend runs. Ambient engine configuration is ignored so it cannot reroute this AX-only form. Element IDs and a snapshot publish only after pinning the exact process generation, window, and bounds; target drift or a missing receipt fails before publication. |
| `--annotate` | Overlay element bounds/IDs on the output image. |
| `--path <file>` / `--save` / `--output` / `-o` | Save the screenshot/annotation to disk. Pixel-only `--no-elements` captures otherwise use the configured default save directory; pass `-` for raw screenshot bytes on stdout. |
| `--json` | Emit structured metadata (recommended for scripting). |
| `--menubar` | Capture menu bar popovers via window list + OCR (useful for status-item settings panels). When `--app` is set, the app name is used as an OCR hint for popover selection. |
| `--timeout <duration>` | Increase overall timeout for large/complex windows (defaults to `20s`, or `60s` with `--analyze`; bare values are milliseconds). |
| `--web-focus` | Opt into an `AXPress` retry on the target `AXWebArea` when a sparse Chromium/Tauri tree hides its content. This can change keyboard focus. |
| `--no-web-focus` | Deprecated compatibility flag. Web focus is already disabled by default. |
| `--depth <n>` | Override AX traversal depth (`PEEKABOO_AX_MAX_DEPTH` fallback, default 12). |
| `--max-elements <n>` | Override maximum collected AX elements (`PEEKABOO_AX_MAX_ELEMENTS` fallback, default 1000). |
| `--max-children <n>` | Override maximum AX children visited per node (`PEEKABOO_AX_MAX_CHILDREN` fallback, default 250). |

With an explicit `--bridge-socket`, omitted or `auto` capture can use classic on that same host when another process
holds the ScreenCaptureKit lease. The selected host must pass readiness and authenticate its process generation,
safe classic path, and request-local engine selection. Explicit `modern`/`sckit` still requires the exact SCK owner;
the CLI does not reroute, change the target, or stop the other process. Unknown readiness and implicit host selection
retain their existing refusal rules.

`--app menubar` captures the strip at the top of the primary display, including with `--no-elements`.
`--menubar` looks for the active popover and reads its text with OCR. When Peekaboo opens a menu extra
and no stable popover window appears, it can search below the menu bar on the clicked display.
Capture bounds use logical points from the top left of the primary display, so displays above it have negative y coordinates.

`--ocr` is additive: Accessibility controls remain the authoritative actionable elements, while Vision text is
returned as `staticText` with global logical bounds and confidence. OCR rows are marked non-actionable and are
refused as element targets; use an explicit exact-window coordinate plus the returned snapshot/reference receipt
when a deliberate pixel click is required. Recognition runs locally on the selected macOS runtime host and does not
use an AI provider, upload pixels, or activate the target app. Explicit remote `--ocr` requires a current Bridge host
advertising `desktopObservationOCR`; older hosts are refused before the new observation mode is sent. Update and
relaunch that host, or pass `--no-remote` to explicitly run Vision OCR in the caller process. The existing `--menubar`
preferred-OCR path retains its legacy Bridge contract. Incomplete AX warnings remain in the successful result so OCR
text never turns missing Accessibility evidence into a false completeness claim.

For agent and automation runs, pass `--path` to a known temporary file when using `see` so capture artifacts land at one exact caller-owned path. Use `peekaboo see --tree --no-screenshot --json` when you need AX metadata without a screenshot artifact.

When a button has no meaningful label of its own, background inspection uses the first readable text it encounters
up to three levels below the button before falling back to its identifier. This also applies to MCP `inspect_ui`.
Only elements reached within the current traversal limits can supply text.

Passive background observations retry one resolve-and-capture transaction when the target's exact receipt changes during capture, then fail closed if it changes again. Foreground capture, explicit web-focus fallback, and menu-opening observations never retry because they can mutate visible desktop state.

Classic (`cg`) window capture excludes attached windows and checks the returned raster against the selected
WindowServer bounds at the capture scale, both before and after conversion to logical 1×. If macOS returns a parent
or composited surface with different dimensions, the command fails before publishing an image or snapshot. A PNG
does not provide a trustworthy global origin, so Peekaboo does not guess a crop or stretch that surface into the
requested window. Missing, invalid, or non-pixel-representable bounds also fail closed. Native synthetic popup/sheet
proof instructions are in [Exact-window capture testing](https://github.com/openclaw/Peekaboo/blob/main/docs/testing/exact-window-capture.md).

Pixel-only `see --no-elements` captures without `--path` write a generated file beneath `PEEKABOO_DEFAULT_SAVE_PATH`, `defaults.savePath`, or the built-in `~/Desktop` default, in that order. Generated names retain a readable timestamp and include a unique token so concurrent callers do not share a path. This also applies with `--json`; `data.files[].path` reports the saved file. Ordinary element-producing `--json` observations without `--path` instead retain the raw image only in managed snapshot storage and return empty `screenshot_raw` and `screenshot_annotated` fields.

## Exact-window ROI capture

`--roi` is a stateless output crop, not persistent window zoom. Peekaboo first resolves and generation-pins one exact WindowServer window, captures and inspects that full window, then emits only the requested rectangle. The request fails if the window moves, resizes, changes owner, is recycled, or the rectangle extends outside the captured window. Pixel output is limited to 8192 pixels per edge and 64 megapixels.

Remote ROI requires Bridge protocol 1.21 with enabled observation and atomic snapshot publication and is rejected before dispatch against an older or restricted host. Returned files and snapshots remain quarantined or unpublished until the client verifies both the exact-window/viewport receipt and every raster's real cropped pixel dimensions. The host commits the snapshot raster, element map, and optional annotation as one transaction. If a validated snapshot is saved but a caller-visible file cannot be installed afterward, the observation remains successful with a warning and omits the unavailable file paths; the independently managed snapshot stays usable. Ordinary full-window `see` remains compatible with older desktop-observation hosts.

Producer-bound references use an independently negotiated Bridge 1.34 client/host capability. A current client does
not infer support from the `1.34` version number alone: an older 1.34 host that cannot advertise producer ownership is
refused before a snapshot is published. The separate Bridge 1.34 targeted Accessibility-value delivery capability
controls click behavior and does not grant snapshot ownership.

ROI coordinates are `x,y,width,height` in top-left-origin, window-local logical points. `--retina` changes the delivered pixel density, not that coordinate system. Pixel alignment can expand a fractional logical rectangle by less than one source pixel; JSON reports both the requested and delivered rectangles.

ROI JSON adds `coordinate_context.viewport`:

- `source_logical_bounds` is the full exact-window frame used for freshness and later dispatch validation.
- `requested_window_relative_bounds` is the caller's window-local rectangle.
- `delivered_window_relative_bounds` is the pixel-aligned rectangle actually emitted.
- `logical_bounds` maps the delivered raster into global logical coordinates.
- `source_image_size` is the uncropped source raster size.

Returned `ui_elements[].bounds` are clipped and translated into ROI-local logical coordinates for presentation. The snapshot retains their global action coordinates, so copy element IDs into element-targeted commands such as `click` and `action` rather than replaying the displayed bounds. `type` does not accept an element ID; focus the field with a background `click`, run `see` again, then type with the new snapshot. For coordinate work, use `coordinate_context.logical_bounds` to convert ROI pixels to global points and pass `--global`, or prefer the MCP `image_pixels`/`normalized` mapping described in [MCP](../MCP.md#exact-window-roi).

## Optional web focus fallback

Modern browsers sometimes keep keyboard focus in the omnibox, which means embedded forms never expose their `AXTextField` nodes to accessibility clients. Peekaboo does not alter focus during ordinary observation. If a browser-native AX inspection is required and DOM-based browser automation is unavailable, pass `--web-focus` (or MCP `web_focus: true`) to enable this retry:

1. `peekaboo see` performs a normal accessibility traversal.
2. If the tree contains at most 20 elements and **zero** text fields, Peekaboo searches only the selected window for an `AXWebArea` or equivalent. Before sending a single `AXPress`, it checks that the web area belongs to that window and process and that the process generation and window bounds still match.
3. After a successful press, the traversal runs **one more time**. If the web view exposes its inputs after gaining focus, they now appear in the JSON output.

Peekaboo skips the press if ownership is uncertain, the request is cancelled, or the detection deadline has passed. Prefer the `browser` tool for Chrome page content because its DOM/accessibility inspection does not need to focus the macOS window.

## JSON output primer

Screen captures keep a display-scoped raster and separate application-scoped Accessibility evidence. The AX map
carries its own process generation; it does not make the screenshot an exact-window capture. Use an explicit
`--window-id` observation when a follow-up coordinate action needs a window-bound capture receipt.

For full-screen captures, `logical_bounds` uses the same top-left origin as `screen list`. A display directly
above the primary has a negative Y origin. The bounds stay in logical points even with `--retina`.

When `--json` is supplied, the CLI prints:

- `snapshot_id` – producer-bound `ps1_` reference for subsequent `click --snapshot …` and `type --snapshot …`.
- `semantic_scope`, `snapshot_reusable`, and `mutation_targeting_available` – authority for the returned semantics. `application_partial` always carries `snapshot_id: null`, an empty `ui_map`, both authority booleans `false`, `interactable_count: 0`, and no actionable/value-settable element claims; its elements are read-only context from the exact window's attested process, not evidence for the requested exact window.
- `ui_map` – path to an existing, producer-owned snapshot file when the selected snapshot manager exposes one locally; otherwise an empty string. In-memory and Bridge-hosted snapshots normally have no caller-local file. An empty map path does not invalidate `snapshot_id`, inline `ui_elements`, or the reported mutation authority; use the snapshot reference for follow-up commands.
- `ui_elements` – flattened AX nodes with honest `is_actionable` and optional `is_value_settable` capability metadata.
- `ui_elements[].is_selected` – optional selection state. For checkboxes, radio buttons and switches, a valid `AXSelected` takes precedence. When it is absent, only a boolean or numeric `0` or `1` in `AXValue` supplies selection state. Mixed values such as `2` and `-1` remain visible in `value`.
- `ui_elements[].selected_text_range` – optional `{location, length}` for the uniquely proven focused text field, in UTF-16 code units. A zero length is a caret; a missing range means unknown, not an empty selection. This is text selection, not `AXSelected`/`is_selected` or `verify --selected`.
- `focused_element` – optional existing observed focus identity (`processIdentifier`, `windowID`, `role`, optional `title`/`identifier`, and `frame`). Its frame uses global logical coordinates even for ROI captures; `identifier` is an AX identifier, not a snapshot-local element ID. Missing focus means unknown, including absent, ambiguous, cached, or application-partial observations—not that no element is focused. This readback does not grant input authority or guarantee that focus remains unchanged; typing still requires its normal snapshot and live receiver checks.
- `coordinate_context` – capture-owned raster mapping. ROI results include the full-window and cropped viewport rectangles described above.
- `interactable_count`, `element_count`, `capture_mode`, and performance metadata for debugging.
- Each `ui_elements[n]` entry mirrors the raw AX metadata we capture—semantic `role`, raw `ax_role`, `title`, `label`, scalar `value`, **`description`**, `role_description`, `help`, `identifier`, known enabled/selected state, value-settable capability, and the keyboard shortcut if one exists. When available, the persisted `ui_map` keeps the same fields for follow-up tools. That makes controls whose name lives only in `AXDescription`, including Chrome toolbar icons and unlabeled sliders, searchable without relying on coordinates.
- GLM vision model analysis responses are converted from the model's 0-1000 bounding box space into delivered screenshot pixels before they are printed. Screenshot pixels are not CLI `click --at` coordinates: map them through `coordinate_context` to global logical points before using `--global`, or use the MCP `image_pixels`/`normalized` coordinate mapping.

Use `jq` or any JSON parser to find elements:

```bash
peekaboo see --app "Safari" --json --path /tmp/safari-see.png \
  | jq '.data.ui_elements[] | select(.label | test("Sign in"; "i"))'

# Toolbar buttons that only expose AXDescription:
peekaboo see --app "Google Chrome" --json --path /tmp/chrome-see.png \
  | jq '.data.ui_elements[] | select((.description // "") | test("Wingman"; "i"))'

# Inspect already-proven focus without opening the snapshot file:
peekaboo see --window-id 12345 --tree --no-screenshot --json \
  | jq '.data.focused_element // null'

# Inspect a freshly observed text selection (UTF-16 offsets, not character counts):
peekaboo see --window-id 12345 --tree --no-screenshot --json \
  | jq '.data.ui_elements[] | select(.selected_text_range != null) | {id, selected_text_range}'
```

Selection readback is optional and read-only. It reads no selected-text content and never activates or focuses the
field. The same native receiver must retain its identity, focus, and nonsecure metadata across the range read.
Cached, application-partial, truncated, ambiguous, secure, or unreadable evidence omits the range. Its shared probe
budget is at most 50 ms and one quarter of the observation's remaining time; it never extends that deadline. A
missing range can therefore also mean the app could not answer in time. Older hosts can omit it. Selection is
presentation evidence, not permission to reuse an old snapshot or skip live input validation.

The shared reader also withholds post-mutation value evidence when security metadata is unreadable; see
[`set-value` outcome guidance](set-value.md#notes) before deciding whether an accepted write can be retried.

## Troubleshooting tips

- Actionable snapshots on an explicit Bridge host require authenticated, producer-bound snapshot support (protocol 1.34 or newer), not just the older explicit-publication or fresh-AX capability. Public CLI automation intentionally negotiates protocol 1.28 on arbitrary custom sockets, even with a current signed host that advertises `desktopObservationFreshAccessibilityTree`. Use the host's standard socket or its actual runtime-derived canonical build-scoped daemon socket, or omit `--bridge-socket` for normal host selection; updating the binary alone does not establish custom-socket trust. `--trusted-host-team-id` is only for receipt validation, not an automation trust override.
- `--verbose` adds a content-free observed-focus summary to the existing capture log (`debug_logs` in JSON mode): raw true/false/unknown `AXFocused` counts, focused element types, `rawResolver`, and cache/partial/truncation/attached-receipt flags. Raw counts include menu-bar nodes; the resolver retains its existing menu-bar exclusion. `rawResolver` describes the boolean-only candidates, while `attached` reflects the final observation, which may additionally corroborate the native application receiver. ROI-filtered captures skip raw re-resolution because their cropped subset cannot explain the original observation's focus. Logging itself adds no Accessibility reads or input authority.
- Some apps mark focused ancestor groups as well as their text field. A fresh, complete exact-window observation can resolve that ambiguity only when the application's native focused reference stays unchanged across traversal, uniquely matches a genuinely focused captured node, and proves the same process/window ownership. The optional initial focus read reserves most of the remaining deadline for ordinary traversal; it never restarts the observation timeout. Missing or unstable evidence stays unknown; cached, application-partial and truncated captures cannot use this additional corroboration. Input still performs its normal live receiver and key-window validation.

- An inconsistent-response-evidence refusal means the returned capture could not be verified against the request. Check the specific evidence named in the error. Use `--verbose` to identify the selected runtime and Bridge socket before inspecting that host; a current client and host can still hit a runtime bug, so an update is not assumed to resolve every verification refusal.

Observation verification and MCP image reloads limit each artifact to 256 MiB. Reads retain one regular-file
descriptor and reject files that grow or change during the read. Ordinary symlink paths remain supported;
oversized or replaced artifacts fail before their content is published.

Remote observations stage screenshot files privately until the response identity, signed content, and raster
dimensions validate. Rejected evidence leaves an existing caller destination intact and does not create a new
caller-visible image. Valid-raster `ACCESSIBILITY_INCOMPLETE` failures retain their documented screenshot behavior.

- If the CLI reports **blind typing**, pass an explicit `--app`, `--pid`, `--window-id`, or fresh `--snapshot` so `type` can resolve a background target process, or add `--foreground` when the target app requires focused keyboard input.
- If a concrete snapshot reports no unique live host affinity, keep the producing host running or capture again. Do
  not rewrite the reference, switch to a legacy timestamp ID, or force a different Bridge socket: explicit sockets
  and `--no-remote` intentionally refuse references they do not own.
- If JSON/text output reports an AX time deadline, rerun with a longer `--timeout` or a narrower exact-window target. Increase `--depth`, `--max-elements`, or `--max-children` only when the corresponding structural cap is reported. A tree-only inspection that reaches a cap before finding any element exits nonzero instead of publishing an unusable empty snapshot; useful partial evidence remains successful and explicitly truncated.
- Peekaboo skips elements with missing or malformed bounds. A partial or invalid frame marks the Accessibility read incomplete, and readable children can still appear. Negative coordinates are valid on other displays.
- Applications can decline an inapplicable child attribute, such as Calculator's Help search-field children after opening a menu. That attribute is treated as absent while readable child lists are retained. A failed batch, unanswered request, or invalid element still marks the Accessibility read incomplete.
- `ACCESSIBILITY_INCOMPLETE` means the exact target exists but an AX-only or combined screenshot+AX observation returned no usable Accessibility elements. This includes legacy Bridge responses that omit the incomplete-read marker: an empty exact-window map is not clean success. Combined failure preserves a valid raster at an explicitly requested `--path` but does not publish the unusable element snapshot. A read-only `--tree --no-screenshot` request can instead return nonempty `application_partial` semantics when the exact WindowServer window still belongs to the requested process but has no AX-window counterpart. That result is explicitly incomplete, has no reusable snapshot or mutation authority, and never claims its elements came from the requested window. Retry the same exact observation once for fresh evidence; if it persists, use `--no-elements` for explicit screenshot-only evidence or add OCR. This code never means the element is absent and never substitutes for `TIMEOUT`; useful nonempty partial evidence remains successful with its warning.
- Missing text fields after an explicit `--web-focus` retry usually means the page is shielding its inputs from AX entirely. For Chrome targets, use the `browser` tool (`status` → `connect` → `snapshot`/`fill`/`click`) after enabling Chrome remote debugging; otherwise rely on image-based hit tests.
- For repeatable local tests, run `pnpm run test:automation:local`; the runner builds the real external CLI, exports its exact `PEEKABOO_CLI_PATH`, launches one owned Playground instance with current v4 syntax, and cleans it up by process-generation receipt. Set `PEEKABOO_PLAYGROUND_APP=/absolute/path/Playground.app` when LaunchServices cannot resolve the signed fixture by name.
- Repeated `see` calls can reuse a short-lived AX tree (~1.5s) while the window bounds and menu-bar collection policy match. Moving or resizing the window forces a new traversal. Use `--fresh` to bypass the cache.

## Smart label placement (`--annotate`)

Before publication, saved images are read through one retained descriptor with a byte limit and checked against
their verified content. Changed or oversized artifacts fail closed. Independently encoded annotations use the
256 MiB capture-image limit; their size is not restricted to that of the raw screenshot.
- The `SmartLabelPlacer` generates external label candidates (above/below/sides/corners) for each element, filters out overlaps/out-of-bounds positions, then scores remaining spots via `AcceleratedTextDetector.scoreRegionForLabelPlacement` to prefer calm regions. Internal placements are a last-resort fallback.
- The detector maps each candidate and its 6-point padding from the top-left of the image to the corresponding bitmap pixels, including on Retina screenshots. It clips the sample to the image edges. Above and below placements get slight bonuses to reduce sideways clutter.
- Preferred orientations nudge horizontally tight elements toward vertical labels when scores tie.
- Run the scoring and rendering tests with `python3 scripts/setup-swift-workspace.py run -- swift test --package-path Core/PeekabooAutomationKit --no-parallel --filter 'ObservationTextDetectorTests|SmartLabelPlacerTests|ObservationAnnotationRendererTests'`.
- Manual validation: `peekaboo see --app Playground --annotate --path /tmp/see.png --json` then inspect the annotated PNG; if labels cover dense UI, capture the repro and adjust padding/scoring before committing.

Chrome window observations accept the application-name suffix and the localized ` - Chrome - <profile>` decoration when comparing Accessibility and WindowServer titles. For en-GB Google Chrome, `see` accepts a trailing ` – <profile>` only if the observed process’s Profiles menu lists multiple profiles and the name matches a menu entry exactly. The document title must still match; process, window ID, geometry, and capture-receipt checks remain required.

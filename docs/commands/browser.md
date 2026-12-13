---
summary: 'Control Chrome page content via peekaboo browser'
read_when:
  - 'automating Chrome DOM content through the browser MCP bridge'
  - 'inspecting browser console, network, screenshots, or traces'
---

# `peekaboo browser`

`browser` is the CLI wrapper around Peekaboo's browser MCP tool. It handles page-level Chrome operations such as connection status, navigation, snapshots, element actions, console/network inspection, screenshots, and performance traces. Use native Peekaboo commands for browser chrome, macOS dialogs, menus, and windows.

The action is positional and defaults to `status`.

```bash
peekaboo browser status --json
peekaboo browser connect --channel stable --foreground
peekaboo browser connect --browser-url http://127.0.0.1:9222 --foreground
peekaboo browser new-page --url https://example.com --foreground
peekaboo browser snapshot --page-id 2 --path /tmp/page.txt --foreground
```

Use `peekaboo browser --help` for the complete action-specific option set. Page-scoped automation should retain the returned page ID and pass `--page-id` on later calls so concurrent browser work cannot redirect it.

The CLI is background-only by default. Chrome DevTools MCP 1.16.0's bundled Puppeteer grants browser user activation to
every page evaluation, including evaluation used internally for stable-DOM waits, snapshots, and element
geometry. Default mode therefore exposes only source-audited routes that cannot enter that evaluation path. Page
discovery, snapshots, navigation, waits, element interaction, and arbitrary script evaluation refuse before provider
I/O unless the caller passes `--foreground`; accepted calls report `browser_protocol` / `foreground` delivery even if
the page remains visually behind another app. Exact positive-ID network lookup, viewport screenshot without an element,
console listing, emulation, Lighthouse, performance trace operations, and heap capture retain background routes.
Those source-audited calls report `browser_protocol` / `background` delivery.
Full-page screenshots and screencast tools require foreground authority. Transparent viewport screenshots through raw
`take_screenshot` with `omitBackground` retain the background route. Upstream network-mocking, logpoint, WebAuthn, heap-context,
DevTools UI/comment, and slim tools remain unavailable. Raw `evaluate_script` accepts inline code but refuses the new
`sourcePath` file-source argument. Provider config discovery is disabled to keep routing and filesystem authority
under Peekaboo's control.
Peekaboo disables DevTools comments and rejects `selector` on raw `take_snapshot` calls before dispatch.
Extension service-worker arguments, transient connection retries, and upstream idle disconnect/reconnect remain
disabled. Same-document
navigation metadata does not preserve old element capabilities after a mutation.
All default calls require an existing exact browser connection receipt and never ambiently auto-connect. With explicit
`--foreground`, only standalone CLI page actions may auto-connect when no receipt exists. Persistent MCP, Agent, and
Bridge-scoped page actions never ambiently auto-connect.
Use explicit `connect` for a foreground-authorized child, or transfer an exact signed handoff into a background
Bridge-scoped MCP child. `connect` can surface Chrome's remote-debugging permission UI, so it is classified as a
foreground mutation and requires explicit `--foreground`. The same flag is required for `--bring-to-front` or a
foreground new page. If no exact live connection exists, default-mode actions fail before dispatch and ask you to
connect explicitly.
In `--json` output, canonical action outcome, effect, retry safety, mutation-dispatch state, and exact desktop target
metadata are projected into the standard root CLI envelope. The original MCP metadata remains under `data.meta` for
tool-specific consumers.

If a status request times out or its transport fails, connection state, tool count, and Chrome discovery are unknown,
not a confirmed disconnection or absence. Output marks `status_observation=indeterminate` and uses JSON `null` for
`connected`, `tool_count`, `browser_count`, and `channels`. Any retained exact connection fields identify only the
last confirmed connection. A failed status observation does not explain or resolve an earlier uncertain action.
If connect may have dispatched but cannot supply trustworthy target attribution, it remains indeterminate and unsafe
to retry; its bounded original failure diagnostic accompanies the attribution error without creating a target receipt.

Cancellation and connection deadlines stop waiting for native application metadata without waiting for an already-running
synchronous getter to finish. Its late result is ignored. Failure cleanup reconciles the retained provider and target
reservation without starting another metadata read; a connected provider or uncertain teardown retains ownership.
This cleanup is not a fresh browser observation and cannot replace receipt validation on a later call.
If a new connection has already verified and published its receipt and session epoch, cancellation of the following
metadata observation retains that connection but reports an indeterminate, unsafe-to-retry result. This also applies to
automatic setup before a browser leaf call: the requested leaf remains undispatched while the setup result is uncertain.
Incomplete startup and actual authority loss still clean up; observe status before deciding whether to reconnect.

`dom-click --page-id <id> --uid <uid> --foreground` invokes one synthetic `element.click()` through the pinned
provider's `evaluate_script` route. It avoids CDP/Puppeteer pointer input, but evaluation still grants browser user
activation: background mode refuses before provider I/O and authorized calls report foreground delivery. It is not
background-safe and does not guarantee Chrome will remain behind another app.

This is not a trusted pointer click: it does not move the pointer, hit-test, or send a pointer-down/up sequence.
Disabled controls can do nothing, and handlers requiring trusted input may not react. `double` and `include_snapshot`
do not apply. A successful script return means only that the invocation returned, not that a handler ran, navigation
completed, or the intended effect occurred. Observe the intended page before deciding whether to retry.
The CLI retains its existing numeric page ID and snapshot-local UID compatibility boundary; this action does not add
durable cross-invocation capabilities. Persistent MCP/Agent callers use the caller-owned references described below.

Browser state is owned by one current-build reusable daemon across CLI invocations, or by the authenticated GUI host
selected with `--bridge-socket`. Keep that same socket on connect, status, page actions, and disconnect. `bridge status`
reports general host availability; it does not select a browser connection for later commands. Historical daemon sockets
that fail local host-signature authentication are excluded from the mutation inventory, without authorizing them or
treating an authenticated host's timeout as absence. An explicitly selected untrusted host still fails closed.
Channel connection requires exactly
one running official Google-signed Chrome process (Team ID `EQHXZ8M8AV`). Peekaboo pins the signed channel identifier,
Team ID, and CDHash to its PID generation, safely reads that channel's standard `DevToolsActivePort`, proves its unique
loopback listener belongs to the detected PID/process generation, and gives Chrome DevTools MCP that exact WebSocket.
The provider retains one connection through Chrome's approval prompt, `Browser.getVersion` verification, and all page
operations. Peekaboo rechecks signer and listener ownership before publishing the receipt. When more than one process
shares a channel, use `--browser-url` with one loopback
DevTools HTTP endpoint. That explicit URL is also the compatibility path for custom or non-Google-signed debuggable
browsers and does not claim native channel signer authority. Connection output includes the combined process and
DevTools identity receipt. If the daemon, Chrome generation, signer, listening socket, or endpoint changes, later calls
fail and require an explicit reconnect.

Chrome's approval-mode listener intentionally returns 404 for `/json/version`; use `--channel stable` for that listener.
Explicit `--browser-url` requires HTTP discovery. Enable remote debugging at `chrome://inspect/#remote-debugging`
and approve the connection prompt; a pipe-only launch does not expose a TCP endpoint. The provider never automatically
reopens a failed connection or switches to another Chrome instance.
A refused first connection remains a failed attempt for ordinary tools too. Cached connection verification stops
reporting success after its retained socket disconnects; neither case silently opens another approval request.

A Bridge host-authentication error names the socket, peer PID when available, and failed check (kernel CDHash,
Apple-anchored signature, signature/hash binding, or allowed Team ID). Relaunch the released signed host at that socket;
after replacing a daemon executable, stop its old process and restart it from the current signed CLI. Do not disable
signature checks or change Chrome permissions to repair a Bridge authentication failure. A refused `Browser.getVersion`
is a separate Chrome approval/endpoint failure: inspect `browser status` on the same host and
`chrome://inspect/#remote-debugging`, verify the intended profile, and explicitly reconnect after resolving approval.
That failure does not establish a usable connection receipt and is never retried automatically.

Browser `type` and `press-key` require `--uid` from a fresh snapshot. Peekaboo focuses that exact page element and sends
the keyboard operation as one daemon-owned sequence rather than inheriting whichever control another caller focused.
Persistent MCP and Agent callers, including Bridge-routed Agents, receive opaque, session-owned page and element
references instead of these raw CLI compatibility values. Those references bind the exact provider child and cannot
cross caller sessions. A newer snapshot or navigation expires the affected page's element references. Closing a page
expires that page's namespace; disconnect, connection replacement, or session end expires the complete caller
namespace. A current Bridge host also supports caller-scoped opaque-reference MCP sessions through an explicit
authenticated handoff. First run
`peekaboo browser connect --foreground --bridge-socket <socket> --handoff-file <absolute-private-path>` to connect the exact
browser and atomically write its signed one-shot receipt. Then start
`peekaboo mcp serve --bridge-socket <same-socket> --browser-handoff <same-path>`. The Bridge validates the caller, listener
generation, exact target receipt, claim, and provider epoch before creating a separate scoped child; status, execution,
disconnect, and end stay bound to that namespace, and no request can fall back to the Bridge's root browser connection.
Older or incompatible hosts refuse the handoff before MCP serving begins.

The handoff path requires a current-user-owned parent directory with mode `0700` and a current-user-owned regular,
single-link receipt with mode `0600`. Both must have zero extended ACLs and zero extended attributes, including OS
provenance; symlink paths are refused. `mkdir -m 700` establishes the necessary parent mode but is not sufficient:
newly created directories and files can carry OS metadata, and mode changes do not remove it. Diagnostics distinguish
detected attributes, detected ACLs, and inspection failures, naming the parent or receipt without reading or printing
attribute values. This is diagnostic guidance, not compatibility with metadata-producing environments. An unsafe
parent is refused before connect runtime construction; an unsafe newly created receipt fails publication and triggers
the existing reserved-target disconnect. MCP receipt loading fails before runtime construction, with no fallback.

`browser upload-file` requires `--page-id`, a fresh file-input `--uid`, and an absolute `--path` to a current-user
regular file no larger than 100 MiB. Peekaboo never grants Chrome DevTools MCP unrestricted filesystem access. The daemon
copies the already-open source into its private browser-session temporary root, preserves only the source basename, and
retains that read-only copy until disconnect so delayed page reads and form submission remain valid. Symlinks,
directories, special files, traversal paths, ownership changes, and size or identity races fail before browser dispatch.

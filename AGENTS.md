# Repository Guidelines

## Start Here
- Read `~/Projects/agent-scripts/{AGENTS.MD,TOOLS.MD}` before making changes (skip if missing).
- This repo uses git submodules (`AXorcist/`, `Commander/`, `Swiftdansi/`, `Tachikoma/`, `TauTUI/`); update them in their home repos first, then bump pointers here.

## Project Structure & Modules
- `Apps/CLI` contains the SwiftPM package for the command-line tool; commands live under `Apps/CLI/Sources`, and unit/integration tests under `Apps/CLI/Tests`.
- `Apps/Mac`, `Apps/PeekabooInspector`, and `Apps/Playground` host the macOS apps and related tooling; open `Apps/Peekaboo.xcworkspace` for Xcode work.
- Shared logic sits in `Core/PeekabooCore` (automation, agent runtime, visualizer). Keep new utilities there rather than duplicating in apps.
- Git submodules provide foundational pieces: `AXorcist/` (AX automation), `Commander/` (CLI parsing), `Swiftdansi/` (ANSI parsing), `Tachikoma/` (AI providers/MCP), and `TauTUI/`. Update them upstream first, then bump the pointers here.
- Documentation lives in `docs/`; assets and marketing material are in `assets/`.

## Build, Test, and Development Commands
- Current CI baseline is macOS 27 on arm64 with Xcode 27.0 and its bundled Swift toolchain. Keep the macOS 15 deployment targets and the pre-macOS-27 Swift runtime audit intact when changing build settings.
- Run tools directly (runner removed). Use pnpm (Corepack-enabled).
- Build the CLI: `pnpm run build:cli` (debug) or `pnpm run build:swift:all` (universal release). For arm64-only: `pnpm run build:swift`.
- Rebuild the Mac app while editing Swift: `./scripts/build-mac-debug.sh`.
- Validate before handoff: `pnpm run lint` (SwiftLint), `pnpm run format` (SwiftFormat fix; `pnpm run format:check` = CI gate), then `pnpm run test:safe`. Full automation/UI tests: `pnpm run test:automation` or `pnpm run test:all`.
- Tachikoma live provider checks: `pnpm run tachikoma:test:integration`.
- You may run `peekaboo` CLI commands locally for repros/debugging; be mindful they capture the host desktop (screen recording/accessibility permissions required).

## Coding Style & Naming Conventions
- Swift 6.2, 4-space indent, 120-column wrap; explicit `self` is required (SwiftFormat enforces). Run `pnpm run format` before committing.
- SwiftLint config lives in `.swiftlint.yml`; keep new code typed (avoid `Any`), prefer small scoped extensions over large files.
- Write first-party source without explanatory comments. Use clear names and control flow, and test important invariants.
  The ambient-state policy tests check that `test:safe` sets `PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS=false`.
- During source-comment cleanup, preserve licenses, legal notices, shebangs and required compiler, build, lint, type and
  coverage directives. Keep text required by a verified external consumer. Preserve documentation, runtime strings and
  fixtures. Leave generated code, vendored code and submodules intact. Remove trailing spaces and redundant blank lines
  left by deleted comments.
- Follow existing module boundaries: automation APIs in `PeekabooAutomation`, agent glue in `PeekabooAgentRuntime`, UI feedback in `PeekabooVisualizer`.

## Testing Guidelines
- Add regression tests alongside fixes in `Apps/CLI/Tests` (XCTest naming: `ThingTests`). Use `PEEKABOO_INCLUDE_AUTOMATION_TESTS=true` env only when automation permissions are available.
- For local end-to-end runs, ensure macOS Screen Recording and Accessibility are granted (`peekaboo permissions status|grant`).

## Commit & Pull Request Guidelines
- Conventional Commits (`feat|fix|chore|docs|test|refactor|build|ci|style|perf`); scope optional: `feat(cli): add capture retry`.
- Use standard Git commands and stage only the intended paths for each commit.
- Batch git network ops in groups: commit related repo changes first, then push/pull repos together so submodule gitlinks stay coherent.
- PRs should summarize intent, list test commands executed, mention doc updates, and include screenshots or terminal snippets when behavior changes.
- Never release or publish without an explicit release command.
- Peekaboo releases: `docs/RELEASING.md` is the source of truth; `.github/workflows/release.yml` is the only publisher. Merge preparation, wait for green push CI on the exact commit, then rehearse on main with `dry_run=true` and approve the `release` environment. Publication requires a separately authorized annotated SSH-signed tag accepted by `.github/release-allowed-signers` and another environment approval.
- Hosted Actions owns signing/notarization credentials, npm OIDC publication, Homebrew handoff and the appcast closeout PR. Verify the published assets and exact npm tarball integrity, tap formula and merged appcast PR before closeout.
- Published CLI proof: run `npm exec` from `/tmp`; repo cwd may shadow the downloaded package with a local binary.
- During PR triage, keep moving autonomously: fix defects, add obvious scoped features, and rewrite or land what makes sense.
- Before landing every PR, use a completed ClawSweeper review of the full final diff or run autoreview locally if coverage is missing, stale, or uncertain. Resolve actionable findings, recheck changed code, and keep CI green.

## Security & Configuration Tips
- Secrets and provider tokens live under `~/.peekaboo` (managed by Tachikoma); never commit credentials or sample keys.
- Respect permissions flows documented in `docs/permissions.md`; avoid editing derived artifacts—regenerate via the provided scripts instead.

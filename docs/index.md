---
title: Peekaboo documentation
layout: home
summary: 'Entry point for installing, configuring, and using Peekaboo across CLI, MCP, app, and library surfaces.'
description: macOS automation that sees the screen and does the clicks. Native CLI, MCP server, and agent runtime for OpenAI, Claude, Grok, Gemini, and Ollama.
read_when:
  - 'starting with Peekaboo or looking for the right documentation page'
  - 'linking the public documentation hub from README, site, or release notes'
---

# Peekaboo documentation

Peekaboo captures the screen, reads the accessibility tree, and clicks and types for you. Use it from the shell, let its built-in agent plan the steps, or connect Codex, Claude Code, Cursor and other AI clients through MCP. They all share the same commands.

After installing, grant Screen Recording and Accessibility. Then take your first screenshot or hand over a whole task:

```sh
peekaboo see --app Finder --annotate --path finder.png
peekaboo agent "Open Safari and search for Peekaboo" --allow-foreground
```

## Where to start

- **[Install](install.md)** — Homebrew, npm/MCP, source builds.
- **[Quickstart](quickstart.md)** — first capture, first click, first agent run in five minutes.
- **[Platform support](platform-support.md)** — supported macOS, Swift/Xcode, and Node versions by surface.
- **[Permissions](permissions.md)** — what to grant, why, and how to verify.
- **[Configuration](configuration.md)** — environment variables, config files, credential storage.

## What Peekaboo does

- **[Capture & vision](commands/capture.md)** — pixel-accurate screen, window, and menu-bar capture; annotated AX maps.
- **[Automation](automation.md)** — click, type, scroll, drag, hotkeys, menus, dialogs, windows, Spaces.
- **[Agent](commands/agent.md)** — natural-language plan/act loop with provider switching, resumable sessions, and visualizer feedback.
- **[MCP](MCP.md)** — expose every Peekaboo tool to Codex, Claude Code, and Cursor, over stdio or opt-in local HTTP.
- **[Daemon](daemon.md)** — warm CLI runtime, lifecycle, sockets, and migration.
- **[Bridge host](bridge-host.md)** — TCC broker transport, discovery, security, and troubleshooting.

## Reference

- **[Command reference](cli-command-reference.md)** — every CLI command, grouped.
- **[Command index](commands/README.md)** — one page per command with flags and examples.
- **[Architecture](ARCHITECTURE.md)** — Core, CLI, Bridge, Daemon, Visualizer.
- **[AI providers](providers.md)** — current model/provider and credential reference.
- **[Releasing](RELEASING.md)** — versioning, signing, distribution.

## Surfaces

| Surface | Use it for | Entry point |
| --- | --- | --- |
| **CLI** | scripts, ad-hoc captures, CI | `brew install openclaw/tap/peekaboo` |
| **MCP server** | Codex, Claude Code, Cursor | `npx @steipete/peekaboo mcp` |
| **Mac app** | menu-bar visualizer, permission prompts | [Releases](https://github.com/openclaw/Peekaboo/releases/latest) |
| **Library** | embed foundation, protocols, automation, or Bridge in Swift apps and tools | Root `Package.swift` |

## Get help

- File issues: [github.com/openclaw/Peekaboo/issues](https://github.com/openclaw/Peekaboo/issues)
- Source: [github.com/openclaw/Peekaboo](https://github.com/openclaw/Peekaboo)
- Author: [@steipete](https://x.com/steipete)

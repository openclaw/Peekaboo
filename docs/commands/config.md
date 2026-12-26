---
summary: 'Manage Peekaboo configuration and AI providers via peekaboo config'
read_when:
  - 'editing ~/.peekaboo/config.json or credentials safely'
  - 'adding/testing custom AI providers and API keys'
---

# `peekaboo config`

`peekaboo config` owns everything under `~/.peekaboo/`: the JSONC config file, the credential store, and the list of custom AI providers. Each subcommand runs on the main actor so it can call the same `ConfigurationManager` used by the CLI at startup, which means the output always reflects what the runtime will actually load.

## Subcommands
| Subcommand | Purpose | Key flags |
| --- | --- | --- |
| `init` | Create a default `config.json` (respects `--force`) and print provider readiness (env / credentials / OAuth) in human mode. | `--force` overwrites an existing file; `--timeout` bounds live checks (default `30s`; bare values are milliseconds). |
| `show` | Print either the raw file or the fully merged “effective” view (config + env + credentials); human `--effective` also live-validates providers. | `--effective` switches to the merged view; `--timeout` bounds validation with the shared duration grammar; JSON mode emits a standard `{ success, data }` object with no appended text. |
| `edit` | Opens the config in `$EDITOR` (or the `--editor` you pass) and validates the result after you quit. | `--editor` overrides the detected editor; `--timeout` is an optional bound (bare values are milliseconds). Omit it to wait until the editor exits. `--print-path` prints the config path without creating the file or launching an editor. |
| `validate` | Parses the config without writing anything and surfaces syntax/errors. | None. |
| `status` | Display provider credential readiness. | `--timeout` (default `30s`; bare values are milliseconds). |
| `login` | Run an OAuth flow (no API key stored) for supported providers. | `login openai` (ChatGPT/Codex), `login anthropic` (Claude Pro/Max). |
| `credential set` | Validate and store a known provider credential, or store a raw credential key. | With no source, prompts without echo. Scripts use `--credential-stdin --no-input` or an owner-only `--credential-file`; `--timeout` bounds validation. |
| `provider add` | Append or replace a custom AI provider entry. | Positional `<provider-id>` plus `--type openai|anthropic`, `--name`, `--base-url`, `--credential-ref '${NAME}'` or secure credential input, `--headers key:value,…`, `--description`, `--force`, `--dry-run`. |
| `provider list` | Dump configured custom providers plus whether they’re enabled. | `--json` follows the same schema that the runtime loads. |
| `provider test` | Test the configured endpoint and credentials. | Positional `<provider-id>`. |
| `provider remove` | Delete a custom provider entry. | Positional `<provider-id>` plus optional `--force` and `--dry-run`. |
| `provider models` | List configured models offline, or query an OpenAI-compatible provider with `--discover`. | Positional `<provider-id>` plus optional `--discover` and `--save`. |

## Implementation notes
- The underlying auth/config plumbing lives in the shared Tachikoma library and the `tachikoma config` CLI; Peekaboo sets `TachikomaConfiguration.profileDirectoryName = ".peekaboo"` so both tools read/write the same `~/.peekaboo/credentials` without copying environment variables.
- The loader treats `//` and `/* … */` comments as whitespace before expanding `${VAR}` placeholders. Comments may separate JSON tokens. Splitting a value such as `1/**/2` or leaving a block comment open makes the file invalid. `config validate` exits with an error, and provider updates leave the file untouched.
- The CLI writes configuration warnings and migration notices to stderr once per invocation so scripts can decode the entire `--json` response from stdout.
- `credential set` and `login` write through the shared configuration/auth managers, using macOS file permissions and atomic temp-file renames. Credential input defaults to a no-echo TTY prompt; redirected stdin is read as one line. The prompt restores terminal echo before catchable job-control stops or termination signals, then reapplies no-echo only after a stopped prompt continues. `--credential-file` opens nonblocking without following symlinks, then validates and reads that same descriptor; it accepts only a regular file owned by the current user with mode `0400` or `0600` and no extended ACL.
- `edit --json` writes one result after the editor exits and the CLI reloads the file. Editor output goes to stderr. If the edited file cannot be loaded, the command leaves it in place and exits 1 with `VALIDATION_ERROR`. Human mode keeps its warning.
- `edit --print-path --json` returns the path in `data.path`. Without `--json`, it prints the path alone. Neither form opens an editor or creates the file.
- Provider readiness in human `init`/`show --effective` output is live-validated with per-provider pings (OpenAI/Codex, Anthropic, Grok/xai, Gemini, OpenRouter). Timeouts default to 30s and are caller overridable. JSON mode skips appended readiness text so stdout remains parseable.
- Provider management commands share the same validation helpers: IDs must match `^[A-Za-z0-9-_]+$`, and provider types are limited to `.openai` or `.anthropic`. Non-secret headers passed via `--headers KEY:VALUE,…` are parsed into a `[String:String]` dictionary before being serialized back to disk.
- `provider test` contacts the actual endpoint (respecting proxy, TLS, and custom headers). `provider models` reads configured models without a network request unless `--discover` is passed.
- `provider models --save` preserves existing model capabilities and saves newly discovered models with `supportsTools: false`; enable tool calling in `config.json` only after verifying the endpoint supports it.
- `provider models --discover` lists each model ID once, in the order the provider first returned it. An empty or whitespace-only ID fails the entire discovery and leaves the configuration unchanged.
- With `provider models --json`, success omits both `error` and `data.error`. Discovery failures exit with status 1 and return `success: false`, `error.code: "MODEL_DISCOVERY_FAILED"` and `error.message`. The `data` object retains `providerId`, `source: "api"`, `models: []`, `saved: false` and the original error text in `data.error`.
- All subcommands are `RuntimeOptionsConfigurable`, so global `--json` or `--verbose` flags work uniformly (handy when you script config changes).

## Examples
```bash
# Create a clean config + show the merged view
peekaboo config init --force
peekaboo config show --effective

# Locate the config without opening an editor or creating a file
peekaboo config edit --print-path

# Add and validate an OpenRouter key with the no-echo prompt
peekaboo config credential set openrouter
peekaboo agent --model openrouter/xiaomi/mimo-v2.5-pro "summarize this window"

# Noninteractive input never puts the value in argv
printenv OPENAI_API_KEY | peekaboo config credential set openai --credential-stdin --no-input
peekaboo config credential set anthropic --credential-file /secure/path/anthropic.key --no-input

# OAuth logins (no API key stored)
peekaboo config login openai
peekaboo config login anthropic

# Manage a custom OpenAI-compatible endpoint by non-secret credential reference
printenv LOCAL_OLLAMA_API_KEY | \
  peekaboo config credential set LOCAL_OLLAMA_API_KEY --credential-stdin --no-input
peekaboo config provider add local-ollama \
  --type openai \
  --name "Local Ollama" \
  --base-url "http://localhost:11434/v1" \
  --credential-ref '${LOCAL_OLLAMA_API_KEY}'
peekaboo config provider test local-ollama
peekaboo config provider models local-ollama --discover --save
peekaboo config provider remove local-ollama --force

# Add TrustedRouter, then list the models its public catalog offers
peekaboo config credential set TRUSTEDROUTER_API_KEY
peekaboo config provider add trustedrouter \
  --type openai \
  --name "TrustedRouter" \
  --base-url "https://api.trustedrouter.com/v1" \
  --credential-ref '${TRUSTEDROUTER_API_KEY}' \
  --headers "X-Title:Peekaboo"
peekaboo config provider models trustedrouter --discover
```

Create a TrustedRouter key at [trustedrouter.com](https://trustedrouter.com/console/api-keys?utm_source=peekaboo).
Its models use vendor-prefixed IDs such as `anthropic/claude-sonnet-5.5`, listed at
<https://api.trustedrouter.com/v1/models>.

The old positional credential and `provider add --api-key` remain available for script compatibility, but are
deprecated because command arguments are visible to process-listing tools. They emit a warning that never includes
the credential value.

## Troubleshooting
- Verify Screen Recording + Accessibility permissions (`peekaboo permissions status`).
- Confirm your process with `peekaboo app list`, its exact window with `peekaboo window list`, and current UI with `peekaboo see` before rerunning.
- Re-run with `--json` or `--verbose` to surface detailed errors.

---
summary: 'Peekaboo unified log queries with pblog'
read_when:
  - 'Filtering logs by subsystem or searching for literal text'
---

# pblog - Peekaboo Log Viewer

`./scripts/pblog.sh` queries the macOS unified log for Peekaboo events. Run `./scripts/pblog.sh --help` for the option list.

## Quick Start

```bash
# View recent logs (last 50 lines from past 5 minutes)
./scripts/pblog.sh

# Stream logs continuously
./scripts/pblog.sh -f

# Show only errors
./scripts/pblog.sh -e

# Debug specific service
./scripts/pblog.sh -c ClickService -d
```

## Private values

By default, macOS redacts dynamic values in logs, showing `<private>` instead:

```
Peekaboo: Clicked element <private> at coordinates <private>
```

See [logging profiles](../logging-profiles/README.md) for private logging options and their risks.

## Options

| Flag | Long Option | Description | Default |
|------|-------------|-------------|---------|
| `-n` | `--lines` | Last lines of a completed text query | 50 |
| `-l` | `--last` | Time range to search | 5m |
| `-c` | `--category` | Filter by category | all |
| `-s` | `--search` | Search for specific text | none |
| `-o` | `--output` | Output to file | stdout |
| `-d` | `--debug` | Show debug level logs | info only |
| `-f` | `--follow` | Stream logs continuously | show once |
| `-e` | `--errors` | Show only errors | all levels |
| `--all` | | Show all logs without tail limit | last 50 |
| `--json` | | Output in JSON format | text |
| `--subsystem` | | Filter by specific subsystem | all Peekaboo |
| `-p` | `--private` | Run `sudo -n log` (requires passwordless sudo) | off |

Quote search, category and subsystem values in the shell. They are literal text, not predicates. The script preserves quotes, apostrophes, backslashes and trailing newlines. macOS may reject control characters.

A missing final argument prints `<option> requires a value` to stderr and exits 2 before querying logs. Empty and dash-prefixed arguments count as values.

`--errors` filters by severity (`logType == "error"`), not by event type.

`--json` preserves the producer's framing. Both JSON and `--follow` bypass `tail`, so events stream immediately. A live JSON stream need not be a single JSON document.

Check the exit status even if you see partial output. Failed queries, sudo refusals, invalid tail limits and file errors return nonzero, including when piping through `tail` or writing to a file.

## Peekaboo Subsystems

pblog monitors these subsystems by default:
- `boo.peekaboo.core` - Core services and automation
- `boo.peekaboo.cli` - CLI tool
- `boo.peekaboo.app` - Mac app
- `boo.peekaboo.inspector` - Inspector app
- `boo.peekaboo.playground` - Playground test app
- `boo.peekaboo.axorcist` - AXorcist accessibility library
- `boo.peekaboo` - Mac app components

## Common Usage Patterns

### Debug Element Detection Issues
```bash
./scripts/pblog.sh -c ElementDetectionService -d
```

### Monitor Click Operations
```bash
./scripts/pblog.sh -c ClickService -f
```

### Find Errors in Last Hour
```bash
./scripts/pblog.sh -e -l 1h --all
```

### Search for Specific Text
```bash
./scripts/pblog.sh -s "session" -n 100
```

### Save Logs to File
```bash
./scripts/pblog.sh -l 30m --all -o debug-logs.txt
```

### Monitor Specific App
```bash
./scripts/pblog.sh --subsystem boo.peekaboo.playground -f
```

## Advanced Usage

### Combine Multiple Filters
```bash
# Debug logs from ClickService containing "error"
./scripts/pblog.sh -d -c ClickService -s "error" -f
```

### JSON Output for Processing
```bash
# Export last hour of logs as JSON
./scripts/pblog.sh -l 1h --all --json -o logs.json
```

### Direct Log Commands

If you need more control, you can use the macOS `log` command directly:

```bash
# Show logs with custom predicate
log show --predicate 'subsystem BEGINSWITH "boo.peekaboo" AND eventMessage CONTAINS "click"' --last 5m

# Stream logs with debug level
log stream --predicate 'subsystem == "boo.peekaboo.core"' --level debug
```

## Troubleshooting

### Seeing `<private>` in Logs?

For a one-off query with elevated privileges, run:

```bash
sudo log show --predicate 'subsystem == "boo.peekaboo.core"' --info --last 5m
```

For repeated queries with `--private`, see the [passwordless sudo instructions](../logging-profiles/README.md). Elevated privileges alone may not reveal values redacted when the event was recorded.

### No Logs Appearing?

1. Check if the app is running
2. Verify the subsystem name is correct
3. Try with debug level: `./scripts/pblog.sh -d`
4. Check time range: `./scripts/pblog.sh -l 1h`

### Performance Issues

For large log volumes:
- Use specific time ranges (`-l 5m` instead of `-l 1h`)
- Filter by category (`-c ServiceName`)
- Use search to narrow results (`-s "specific text"`)

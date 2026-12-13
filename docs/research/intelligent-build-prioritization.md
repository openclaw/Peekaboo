---
summary: 'Historical proposal for ordering Poltergeist builds by recent edits'
read_when:
  - 'Evaluating how shared Core changes could affect build order'
---

# Intelligent Build Prioritization

Historical proposal, August 2, 2025. **Not implemented.** The examples and scoring rules describe a possible scheduler, not settings you can enable in Peekaboo.

## Example build orders

- After five Mac app edits in two minutes, a shared Core edit would build the Mac app before the CLI.
- Editing the CLI, then the Mac app, then the CLI again in quick succession would favor the CLI.
- With one build slot and simultaneous edits to both targets, the higher score would win. The other target would wait for the slot.

## Proposed scoring

An edit to a file owned by one target would count as a direct change, with more weight for newer edits. Shared changes would spread their weight across affected targets. Generated changes, such as updates to `Version.swift`, would carry less weight and could be batched.

`changeFrequency` counts edits to the target in the focus window. The target's share of recent edits sets `focusMultiplier`: 1 below 30%, 1.2 from 30%, 1.5 from 50%, and 2 from 80%. `successRate` is the fraction of successful builds.

```text
score = directChanges * 100 + changeFrequency * 50
score *= focusMultiplier
score *= (0.5 + successRate * 0.5)

if (parallelization === 1 && avgBuildTime > 30s) {
    score *= 0.8
}
```

## Proposed queue

The scheduler would batch rapid edits, rescore affected targets and keep one queued request per target. An edit during a build would mark that target for another build. Each free slot would take the highest score. Urgent changes could cancel lower-priority requests still in the queue.

The design assumed two concurrent builds by default, a 10-minute focus window (1–60 minutes) and a 30-minute priority decay time (5–120 minutes). Without prioritization, targets would build in configuration order.

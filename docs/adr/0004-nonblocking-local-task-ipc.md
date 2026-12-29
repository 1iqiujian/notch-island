---
status: accepted
---

# Non-Blocking Local Unix Socket + CLI Protocol for AI and Terminal Task Capsules

AI coding agents (Antigravity, Codex, Claude Code) and long-running terminal tasks report lifecycle states (`running`, `needs_attention`, `completed`, `failed`) to Notch Island over a local Unix domain socket (`~/Library/Application Support/NotchIsland/task.sock`, NDJSON) paired with a zero-dependency native Swift CLI `notch-ctl` bundled inside `NotchIsland.app/Contents/MacOS/notch-ctl`.

- **Silent running, persistent key-node bubbling**: `.running` tasks remain visible in the expanded「任务」tab without popping a bubble; the floating liquid Task Capsule drops cleanly beneath the physical notch (keeping the right menu bar 100% uncluttered) strictly on key milestones (`needs_attention`, `failed`, and `completed`) and persists until clicked, explicitly dismissed directly on the bubble (hover `×` or right-click), or superseded by a new `.running` turn—using purely visual motion with zero sound or system banner alerts.
- **Opt-in per-source integration**: Antigravity (`~/.gemini/config/hooks.json`) and Codex (`~/.codex/hooks.json`) hooks are supported out of the box but remain disabled until explicitly toggled on in Notch Island settings, and toggling them on/off merges/removes only Notch Island's own entries without touching unrelated hooks or `~/.codex/config.toml`.
- **Click-to-focus**: Clicking a task bubble or row opens its originating deep link (`codex://threads/<id>`) or activates the owning application (`Antigravity`, `Codex`, `Terminal`), without implementing synchronous blocking permission-approval RPCs.

## Considered Options

- **Synchronous blocking Allow/Deny approval inside the notch**: Rejected for V1 because blocking agent hooks introduce timeout/deadlock risks if the UI restarts and require bespoke per-agent RPC formats as Claude Code and Codex evolve.
- **Passive log/transcript scraping only**: Rejected because scraping heterogeneous agent logs introduces polling overhead and breaks whenever a tool changes its internal log layout.

## Consequences

- One tiny, agent-agnostic JSON event contract works uniformly across Claude Code hooks, Codex hooks/wrappers, and arbitrary shell build scripts.
- Zero risk of stalling a running agent process even if Notch Island is closed or restarted.
- Inline approval remains cleanly additive in a future version without breaking existing status producers.

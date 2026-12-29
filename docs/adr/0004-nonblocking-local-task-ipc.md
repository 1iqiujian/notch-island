---
status: accepted
---

# Non-Blocking Local Unix Socket + CLI Protocol for AI and Terminal Task Capsules

AI coding agents (Codex, Claude Code) and long-running terminal tasks report lifecycle states (`running`, `needs_attention`, `completed`, `failed`) to Notch Island over a local Unix domain socket paired with a tiny `notch-ctl` helper CLI. Notch Island displays compact progress pills and focuses the originating terminal/application on click, without implementing synchronous blocking permission-approval RPCs.

## Considered Options

- **Synchronous blocking Allow/Deny approval inside the notch**: Rejected for V1 because blocking agent hooks introduce timeout/deadlock risks if the UI restarts and require bespoke per-agent RPC formats as Claude Code and Codex evolve.
- **Passive log/transcript scraping only**: Rejected because scraping heterogeneous agent logs introduces polling overhead and breaks whenever a tool changes its internal log layout.

## Consequences

- One tiny, agent-agnostic JSON event contract works uniformly across Claude Code hooks, Codex hooks/wrappers, and arbitrary shell build scripts.
- Zero risk of stalling a running agent process even if Notch Island is closed or restarted.
- Inline approval remains cleanly additive in a future version without breaking existing status producers.

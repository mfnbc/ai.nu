# Contracts

A contract is a TOML file: who the model is, what it may do, the shape of what it returns. A project keeps its own in
`contracts/`; ai.nu's are found after them. `ai-contract-new` starts one, `ai-contract-lint` checks it.

## Roles on the board

| Role | Contract | Verb | In → out |
|---|---|---|---|
| Planner | `planner` | Investigate | a goal → proposed cards (`ai-plan`) |
| Dispatcher | `dispatcher` | Enrich | ready cards and developers → the next card and who takes it (`ai-work --choose`, `ai-task`) |
| Developer | `worker`, and those that extend it (a project's own); `nu-developer` and `nu-plugin-developer`, still whole contracts of their own | Enact | a card → a patch for review (`ai-work`, `ai-code`) |
| Reviewer | a person or a stronger model; no contract | | a patch → merged or returned |

Without `--choose` no model dispatches: the smallest ready card goes first, to the contract it names.

## A card

Title (imperative) · Goal · Context (files, line ranges) · Acceptance criteria · Out of scope (what must not change) ·
`check`: Nushell that exits non-zero when the criteria are not met. One result, one main file, one session.

## The file

```toml
[metadata]
name = "godot-developer"      # file: godot_developer.toml
version = 5                   # raise it with every change; answers record it
description = "..."           # the dispatcher reads this
extends = "worker"            # optional

[role]
domain = "gdscript+godot4"
persona = "GDScript developer"

[action]
verb = "Enact"                # Enrich | Decide | Investigate | Enact
tools = ["check_gd_syntax", "run_godot"]

[prompt]
system = '''...'''            # only what the parent does not say
lessons = ["..."]             # one mistake each, stated as the rule
```

`extends`: the parent's `prompt.system`, `lessons`, `standards` and `tools` come first and the child's are added; every
other `action` and `role` key of the child replaces the parent's. `metadata` is never inherited. The loaded contract
carries `lineage`, e.g. `["worker v1", "godot-developer v5"]`.

Enrich: `[schema.input]` describes each field in; `[schema.fill.<name>]` is `{type = "string"}`, `{enum = [...]}`, or
`{type = "array", items = {...}, max_items = n}`; types are string, number, integer, boolean, array. The server holds the
answer to it, in the order written. Decide: `[state]` and `[questions.<id>]`.

## Where a rule goes

| It is about | It goes in |
|---|---|
| how work is proposed and handed in | `worker` |
| a language or engine | that developer's contract |
| a project's names, layout, decisions | the project's `AGENTS.md` |
| a mistake a tool can detect | the tool (`nu-check`'s lint table, a project check), not the prompt |

Use the field's own terms (acceptance criteria, patch, pure function, idempotent) and do not define them. Do not describe
tools: their schemas are sent already.

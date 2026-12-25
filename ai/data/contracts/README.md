# Contracts

A contract is a TOML file: who the model is, what it may do, the shape of what it returns. A project keeps its own in
`contracts/`; ai.nu's are found after them. `ai-contract-new` starts one, `ai-contract-lint` checks it.

## Roles on the board

| Role | Contract | Verb | In → out |
|---|---|---|---|
| Planner | `planner` | Investigate | a goal → proposed cards (`ai-plan`) |
| Dispatcher | `dispatcher` | Enrich | ready cards and developers → the next card and who takes it (`ai-work --choose`, `ai-task`) |
| Developer | `worker`, and those that extend it: `nu-developer`, `nu-plugin-developer`, a project's own | Enact | a card → a patch for review (`ai-work`, `ai-code`) |
| Reviewer | `reviewer` | Investigate | a card's patch → findings and a recommendation; a person or a stronger model merges or returns |
| Auditor | `auditor` | Investigate | finished work and a standard → findings with evidence |

Without `--choose` no model dispatches: the smallest ready card goes first, to the contract it names.

A review reads one change against its card; an audit reads finished work against a standard. Neither changes a file:

```nu
ai-code "Review card T012 (board/T012.md)" --contract reviewer --pending --allow-run   # --pending: the waiting patch is laid over its copy
ai-code "Scope: every command in src/ that takes --url. Standard: ..." --contract auditor --allow-run
```

`reviewer` judged six patches of ai.nu's own cards rightly, three of them with a planted fault that the card's check let through; before
it had `patch_diff` it missed one of two. `auditor` found the eight known departures among nineteen commands, and miscounted the
nineteen. Read what they report; close the card yourself.

## Which contract to write

Would it read the same in another project? Then it is a role of the process (the table above) and belongs here. If not:

| The project needs | Write |
|---|---|
| work on its files | no contract: its facts in `AGENTS.md`, its checks in `.ai-code-checks.nuon` |
| work in a language or an engine none of ours knows | a developer: `extends = "worker"`, Enact |
| a judgment in its subject, asked of many records | an expert and its questions, Enrich |

A title is not a role. A new contract needs another input, another output or another standard of evidence.

### Experts and questions

An expert (a philologist, a historian, a mail triager) is a standard of evidence: what counts, what never does. It says
`abstract = true` in `[metadata]`: it is only extended, never asked, and has no `[schema.fill]`. A question extends it:

```toml
# philologist.toml
[metadata]
name = "philologist"
abstract = true
[prompt]
system = '''You are a comparative philologist. You answer one question about one word, from the evidence in the input.'''
lessons = ["Cite no cognate, etymology, verse or translation that the input does not give."]

# oe_pick.toml
[metadata]
name = "oe-pick"
extends = "philologist"
[schema.fill.choice]
enum = ["1", "2", "3"]
[prompt]
system = '''Which Old English word in "candidates" names the same thing as the Hebrew word? "choice": its number.'''
```

- One question, one answer. Two unrelated fields are two contracts.
- Give the verdict a value for "the evidence does not decide" where that can happen.
- An expert is a line or two: who it is, and what never counts as proof. What to look at belongs to the question.
- A field with a known set of values is an `enum`, a candidate's number included: in a free string a model may think aloud. Name
  the values in the prompt too: the model does not see the schema.
- Describe each field of the answer in the prompt, not the JSON: the schema holds the answer to its shape.
- A rule every question of the expert needs goes in the expert; a rule of one question, in its `lessons`.
- Compare a new version with the old one on the same records before it is used: twenty or more, with answers settled by
  something other than either contract. After tuning on them, compare once more on records not seen before.

The last rule is the one that pays. A tidier rewrite of biblexicon's `stem-verdict`, under an expert that opened with "answer from its
consonants, vowels, affixes", read well and went from 22 right of 36 to 17, mostly small words now argued to be nouns from their
form. A one-line expert over the question's old wording gave 24, and 27 against 25 on new words.

A worked example: biblexicon's `biblexicon/contracts/` (four experts, fourteen questions, and a README naming who asks each).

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

# Local patches (not upstream)

This clone has commits not present in `fj0r/ai.nu` upstream. They exist to
fix bugs that surfaced while building tool-calling for a downstream project
(ledger.nu) against a local llama.cpp model. Not pushed anywhere.

## fb09269 — Fix two bugs that silently masked tool-call failures as success

- `ai/common.nu` (`try_json`): success was inferred from `is-not-empty`,
  which can't tell "parsed to an empty/falsy value" (`{}`, `[]`) apart from
  "failed to parse" — broke any zero-argument or all-optional tool call.
- `ai/function.nu` (`closure-run`): `do -i` silently turned a real handler
  exception into a bare `null`, indistinguishable from a legitimate empty
  result.

If you re-clone this repo fresh, or pull from upstream, you'll lose this
fix and likely hit the same bugs again if you're doing tool-calling with a
model that returns unusual (empty, non-string) arguments or that fails a
handler call. Worth reporting upstream or opening a PR against fj0r/ai.nu.

## llama.cpp thinking switch (2026-12-03)

- `ai/clients/openai.nu` (`req`): the thinking switch is also sent as `chat_template_kwargs.enable_thinking`, the
  field llama.cpp's server reads (the top-level `enable_thinking` alone left Gemma 4 thinking into its content).
  Needed by biblexicon_builder's model passes (adjudication, rendering) against a local llama.cpp server.

## Purposes (2026-12-08)

- `ai/data.nu`: a `purpose` table (name, provider, model, temperature, max_tokens, description), created on an
  existing database by `ensure-schema` (called from `call.nu`'s export-env); `session -u <purpose>` resolves it
  (an explicit `-p`/`-m` still wins).
- `ai/config.nu`: `ai-purpose` (list, with the model's thinking switch; no addresses), `ai-config-upsert-purpose`,
  `ai-switch-purpose [--global]`, `ai-purpose-session` (a session record for scripts' `ai-send -s`).
- `ai/call.nu`: `ai-do` and `ai-chat` take `--purpose(-u)`; `ai/completion.nu`: `cmpl-purpose`.
- The purposes themselves live in the local database (`$nu.data-dir/openai.db`), not here: finder (little Gemma),
  reasoner (Big Gemma), second-voice (gpt-oss, `can_disable 0`, effort low).

## Contracts (2026-12-08)

- `ai/contract.nu` (exported from mod.nu): the means to make and use nu-agent contracts (github.com/mfnbc/nu-agent);
  the contracts themselves stay in their projects (`--dir`, else `$env.AI_CONTRACTS`, else `./contracts`).
  `ai-contract-load`, `-list`, `-prompt`, `-install`, `-check`, `-schema`, `-ask`; `ai-ask-batch` (a list of
  {system, user, tag?, schema?} by `--purpose` or a per-call `--url`/`--model`, retried, schema as response_format);
  `ai-json` (a model's answer as JSON). Moved from biblexicon_builder's contract.nu and model.nu.

## Research tools (2026-12-08)

- `ai/data/tools/web.nu`: `web_fetch` returns text by `lynx -dump` (its txt branch returned nothing), markdown by
  html2markdown where installed, cut to `max_chars` (default 12000); `web_search` says plainly when `ddgr` is missing.
- New: `wiki_search` (Wikipedia by default, or Wiktionary; MediaWiki search API, no key), `wiki_page` (a page's
  wikitext: on Wiktionary the etymology and cognate templates), `scholar_search` (OpenAlex: title, year, venue, DOI,
  open-access URL, abstract). All by Nushell's `http get`.

## Request timeout (2026-12-11)

- `ai/clients/openai.nu` (`raw-call`): every request carries `--max-time`, `$env.AI_CONFIG.request_timeout` (default
  15min, set in `ai/mod.nu`). A connection the server dropped silently (a restart) had hung a batch for two days.

## Retrieval and coding under review (2026-12-11; from nu-agent, github.com/mfnbc/nu-agent)

- `crates/nu_plugin_ai_rag`: a vector store (SQLite, f32 vectors): `rag store`, `rag search` (cosine, top k, optional
  source filter), `rag prune`; and nu-agent's `rag shred` (text-splitter, sized in the embedder's own tokens, 480/50 as
  tuned there), now with the Markdown splitter on the raw text (code fences and lines kept) and each passage's
  heading path. Build and register: `cargo build --release` there, then `plugin add
  target/release/nu_plugin_ai_rag`. ai.nu loads without it; the RAG commands say so when it is missing.
- `ai/rag.nu`: `ai-embed-batch` (texts in, vectors out, by the `embedder` purpose, batched; a refused batch is split, an
  over-long text cut), `ai-rag-tokenizer` (a purpose's tokenizer from Hugging Face, kept at
  `ai-rag/tokenizers/<purpose>.json`), `ai-rag-chunk` (by characters, only when there is no tokenizer), `ai-rag-build`
  (passages by `rag shred`, 448 tokens leaving room for the heading path in e5's 512) (a corpus from
  {source, title, text}; chunks keyed by their text, only new ones embedded, stale ones pruned), `ai-rag-search`,
  `ai-rag-list`, `ai-rag-drop`. Corpora in `$nu.data-dir/ai-rag/`.
- `ai/data/tools/nushell.nu`: tools `search_nu_docs`, `nu_help` (the installed Nushell's help, in-process, plugins
  included), `check_nu_syntax` (`nu --ide-check` diagnostics by line, plus command names that would run as missing
  externals), `find_files`, `read_file` (within `$env.AI_CODE_DIR`), `propose_edit`, `propose_write` (to
  `<path>.proposed`), `run_nu` (only when `$env.AI_CODE_ALLOW_RUN`).
- `ai/corpora.nu`: `ai-rag-nushell` (the `nushell` corpus: every installed command's help, the book, cookbook, language
  guide and two years of release notes from nushell.github.io). `ai/code.nu`: `ai-code` (a contract with tools as a loop: turn
  limit, tools run in order, the session saved and resumable with `--resume`), `ai-code-proposals`.
- `ai/data/contracts/nu_developer.toml`: the coding contract (Enact), with a Lessons section kept by the reviewer.
- `ai/contract.nu`: contracts may declare Investigate and Enact (run by ai-code); ai-contract-ask stays Enrich.
- `.claude/skills/ai-code/SKILL.md`: the reviewer's side (when to delegate, brief, review, tune).

## Coding standards (2026-12-11)

- A contract may declare `[[standards]]` (repository, file, sections, reference globs). ai-code adds those sections to
  the instructions as they are upstream, recording the revision in the session log; ai-rag-nushell puts the reference
  files in the `nushell` corpus (search_nu_docs takes `source`, e.g. `nushell-craft`). Checkouts in
  `$nu.data-dir/ai-standards`, pulled by `ai-standards-update`.
- nu-developer (v3) follows hustcer/nushell-craft's nushell-pro (MIT): its Cross-Cutting Guardrails, Review Order and
  Validation. The same checkout is linked as a Claude skill (`~/.claude/skills/nushell-pro`), so the reviewer holds
  the coder to the standard it was given.
- check_nu_syntax's scratch file comes from `mktemp`, as the standard asks.
- nu-developer v4 adds nushell-prophet/nushell-skills' nushell-style (agent tips, command choices, quoting, pipeline
  principles) and YPares/agent-skills' nushell-usage (critical distinctions), both MIT. The contract states the
  precedence: nushell-pro on correctness and security, then a file's own style, then nushell-style, then
  nushell-usage. A section name ending in `*` takes every section beginning with it. All three repositories'
  references go in the corpus. Linked as Claude skills too: nushell-style, nushell-usage, and nushell-plugin-builder
  (YPares, for the Rust plugins, which stay the reviewer's work).

## Rust plugin work under review (2026-12-11)

- `ai/data/tools/rust.nu`: `cargo_check` compiles a crate with the proposals applied. It works on a scratch copy
  (rsync), lays each `<path>.proposed` over its file, and shares the crate's own target directory, so a warm check
  takes under a second. Check and debug-test builds never touch the release binaries a shell has registered.
  `tests: true` runs `cargo test`, but only when the session allows running code.
- `ai/data/contracts/nu_plugin_developer.toml`: the plugin contract (Enact, 40 turns), with YPares' nushell-plugin-builder
  as its standard. Its workflow loops propose, then cargo_check, until the crate compiles.
- `ai-rag-nu-plugin`: the `nu-plugin` corpus. It holds:
  - nu-plugin, whole, and the parts of nu-protocol a plugin author touches (values, pipelines, signatures, types,
    spans, examples, LabeledError, plugin), at the installed version, from the cargo registry;
  - Nushell's example plugins at the matching tag;
  - the book's and contributor book's plugin chapters;
  - the standard's references.
- The search tool's description now covers both corpora; the session's contract picks which.

## ai-task: the front door to contracts (2026-12-11)

- `ai/contract.nu`: contracts are found in the project's directory (--dir, `$env.AI_CONTRACTS`, else ./contracts),
  then in ai.nu's own (`ai/data/contracts`). A project's contract shadows ai.nu's of the same name. `ai-contract-list`
  lists both, with where each came from; `cmpl-contract` completes the names.
- `ai/code.nu`: `ai-task`. Name the contract (-c), or the `finder` purpose picks one among the eligible contracts:
  Enrich for piped records, Investigate/Enact for a task in words. Its answer is constrained to their names or none,
  with a reason, and printed before it runs; `--pick` only shows it. It runs Enrich by ai-contract-ask, the others by
  ai-code. Picking takes under a second.

## ai-code: a gate on turns without a proposal; ai-code-log

- `ai-code`'s loop (Enact contracts): after `GATE_AFTER` (10) turns without a proposal, every tool but the propose
  tools, read_file and check_nu_syntax is closed until it proposes; in the last two turns only the propose tools
  remain. Calls to a closed tool are refused (the server does not enforce the offered list). Notes in the tool
  results flag a repeated call, a run of five lookup-only turns, and the approaching gate.
- `nu-check` (check_nu_syntax): diagnostics whose span lies past the checked code are inside the modules it imports
  and are counted, not attributed to its line 1; with a path, the commands that file (or its proposal) defines are
  known.
- `ai-code-log [-n -d]`: the saved sessions, newest first (when, task, contract, model, turns, calls, proposed, log).
  Proposed by the local model under nu-developer v6, reviewed.
- nu-developer v5/v6: edge cases are tried (run_nu) or handled both ways, not searched; propose early, refine by
  proposing again; Lessons on `glob` with no matches, `?` vs a wrong type, `reduce --fold`.
- `ai-rag-nu-plugin`: the example plugins' sparse checkout reports its failure and repairs a partial clone.

## ai-code: steps, and attempts that are run

- `ai-code --steps(-s) [...]` (and `ai-task -s`): the task is the goal; the steps come one at a time, each when the
  last is answered, in the same session, each with its own turn budget.
- `run_nu` runs in a scratch copy of the project with the proposals applied (`data/tools/scratch.nu`,
  `proposal-scratch`, shared with `cargo_check`): the model calls the code it proposed on real data. Files over 64 MB
  are not copied.
- nu-developer v7, nu-plugin-developer v2: small attempts, each tried (propose the smallest real version, run or
  compile it, read the result, extend), in place of verifying everything before the first proposal.

## System One decisions (decide.nu) and the Decide contract verb

- `ai/decide.nu`: typed decisions by a System One model (Jev's `POST <baseurl>/systemone`; CLM,
  github.com/Contrastive-LM/CLM, serves the same and `POST <baseurl>/rank`). `ai-noul`, `ai-choice`, `ai-score`
  build the questions; `ai-decide` asks them of each state piped in; `ai-rank` ranks answers. Who answers is a
  purpose (default `decider`), its provider's baseurl and key.
- The phrasing is CLM's (trained on question -> answer pairs): a question asks, its criteria are its answers (a
  noul's yes and no are required); a state goes as prose (`key: value` lines); a choice's labels go as neutral keys
  and come back mapped (a label's own words swayed the answer in tests).
- Contracts: verb `Decide` (`[state] fields`, `[questions.<id>]` with type, question, answers/yes/no/levels and a
  `threshold`); `ai-contract-decide` returns the answers, `decided` (null below the threshold) and `open`; no
  `[prompt]` needed. `ai-task` routes piped records to Enrich or Decide contracts.
- `.ai-code-link` (2026-12-12): directories a project lists there are symlinked into ai-code's scratch copy, so the
  coder runs its code on real data; writes through a link reach the real files, so code under test takes its output
  paths as flags (nu-developer v9's Lessons say so, with the empty `math` and record-literal edits).
- ai-code's automatic checks (2026-12-12): after a turn that proposes, each proposed .nu file is parse-checked and
  `--try <code>` runs against the proposals in the scratch copy; the results go back to the model. With `--no-think`
  and a terse task this is the quick mode: try, check, correct.
- Godot coder (2026-12-18): `ai/data/tools/godot.nu` adds search_godot_docs, check_gd_syntax (the engine's `--check-only`
  on the scratch copy, then gdlint from `$nu.cache-dir/ai-code/gdtoolkit`) and run_godot (a test scene headless, frame
  rate pinned); `ai-rag-godot` (ai/corpora.nu) builds the `godot` corpus from `godot --doctool` (the installed engine's
  signatures; this Arch build has no descriptions) and the GDScript guides of godot-docs; ai-code parse-checks every
  proposed .gd file after a turn that proposes. The contract itself is the project's: godot-remake/contracts/godot_developer.toml
  in Space-Vikings-Resurrected, used with `--contracts contracts -c godot-developer`.

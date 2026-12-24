---
name: ai-code
description: Delegate Nushell coding to the local model through ai.nu's ai-code (Qwen under the nu-developer contract, with the Nushell docs RAG), then review, correct and tune. Use for one-off Nushell scripts, new Nushell commands and Nushell-only changes in any project, when the local reasoner is up.
---

# Delegating Nushell work to ai-code

The local model writes the Nushell; I direct and review. It reads the project, searches the current Nushell docs
(`nushell` corpus) and the installed `help`, parse-checks its code, and writes **proposals** (`<path>.proposed`).
It never writes a project file. I decide what is applied.

## When to delegate

- Delegate Nushell-only work with a clear specification: new commands, scripts, data transforms, small refactors in
  `.nu` files.
- Delegate Rust plugin work too, under `-c nu-plugin-developer`. That runs on the `nu-plugin` corpus, and `cargo_check`
  compiles its proposals on a scratch copy.
  - Review the diff, build for real (`cargo build --release`), `plugin add`, and run the command on real data before
    applying anything. A plugin that compiles can still be wrong.
- Keep it myself when:
  - it is byte-level Hebrew work, where a subtle mistake corrupts data silently (or delegate it and test exhaustively);
  - it needs a judgment of method;
  - it spans many files and depends on a design that is still in my head.
- The reasoner must be up: `ai-purpose` lists it.

## Brief

`ai-task "<task>"` lets the finder pick the contract (`--pick` to see the choice), or name it with `-c`. `ai-code` is
the same loop with the contract given.

```nu
nu -c 'use ~/prj/ai.nu/ai *; ai-code "<task>" -d <project> -f [<files to show up front>]'
```

- Brief in steps, not all at once: the task is the goal in a sentence or two, and `-s [...]` gives the work in order,
  smallest real version first, then one piece per step (a flag, an edge case, the error handling). Each step is
  given when the last is answered, in the same session. The model works in small attempts (contract v7): propose,
  try, learn, extend. Everything at once makes it over-verify and stall.
- Each step states names, inputs and outputs (types) as a specification. Give an example call and its expected
  result when the behaviour isn't obvious.
- `-f` puts files in front of the model, so it needn't search for them.
- `--allow-run` lets it run its proposals (`run_nu`, in a scratch copy of the project with the proposals applied). The
  project's files are safe; what the code reaches by absolute path ($nu.data-dir, a database elsewhere) is not, so
  allow it when nothing the task touches writes outside the project.
- A question, not a change ("why does…", a census, a review): `--analysis`. It closes the propose tools and the gate
  that asks for proposals, and the answer is the result. Writing "analysis only, propose no file" in the task is not
  enough: the gate still closed `run_nu` until it proposed something (2026-12-22).
- A long task goes in a background Bash call. Its log is in `$nu.data-dir/ai-code/`.

### Quick mode: try, check, correct (2026-12-12)

The more a brief tells Qwen, the more it deliberates; on a real brief one turn thought until it timed out. What
works better is a terse task and the tools doing the correcting:

```nu
ai-code "<the change in one or two sentences>" -d <project> --allow-run --no-think --try "<code that exercises it>"
```

- After every turn that proposes, the loop parse-checks each proposed .nu file and runs `--try` against the
  proposals in the scratch copy, and gives the results back as facts; the model fixes what failed.
- The `--try` code is where the specification lives: it must FAIL (`error make`) when the result is wrong, a
  comparison with the real output or an expected count, so the exit code tells the model. A try that only prints let
  an empty matrix pass as "exit 0" (link-records, 2026-12-12).
- Data the code reads is linked into the copy by the project's `.ai-code-link`; outputs go to paths in the copy.
- `--turn-tokens` (16k) caps a turn; a turn that only thought is asked to act.

### A board instead of a brief each time

Tasks can wait as cards in the project, `board/T001.md` each (kept in git), and `ai-work` takes them:

```nu
ai-board-add 'middle: the median of a list' "<the brief>" --size S --files [stats.nu] --check "<Nushell that fails when it is wrong>"
ai-work --purpose reasoner --allow-run -n 3   # takes three cards in turn; --choose: see Roles
ai-board-show                                 # by status; ai-board-card T001 for one card with its log
ai-board-accept T001                          # after its proposals are applied (mv) or deleted
ai-board-return T001 "<what is still wrong>"  # the next session starts from this line and its earlier proposals
```

- A good card: one file (named in `--files`), one stated structure, counterexamples (what must not change), and a check
  it can run, under two minutes. The brief says where to start. A question is `--kind analysis`: it proposes nothing.
- The check runs in a copy with the proposals applied, and must exit non-zero when the result is wrong. Its verdict is
  recorded, not obeyed: a card in review may say FAIL. Read the log before the diff: `NOT finished`, `recurring errors`.
- The model may split its card. The parts are `proposed`: read them, edit the files if need be, then `ai-board-accept`
  each (-> ready); the card itself comes up again when they are done. To refuse a split, delete the parts' files and
  `ai-board-return` the card.
- Turns that run out cost a round, as a return does; the third blocks the card for a person: rewrite its brief, then
  `ai-board-return` it.
- Two workers (one per server purpose) may run on one board. A card waits while another that is being done, or whose
  proposals are not reviewed yet, has the same file: review promptly or the board stalls.
- A killed worker's card is freed by the next `ai-work`, or by `ai-board-release`. Its proposals stay in the project,
  unlisted: `ai-code-proposals`.
- Only the reviewer accepts and applies. Neither the worker nor the model has a way to.

### Roles

- Planner: `ai-plan "<goal>" -d <project>` adds `proposed` cards. Read each, edit its file if need be, then
  `ai-board-accept` it; delete the file to refuse it.
- Dispatcher: `ai-work --choose` picks the next card, and the contract of a card that names none; `ai-task` picks the
  contract of a single task.
- Developer: the card's `contract`, the project's own or ai.nu's.
- Reviewer: me.

A project complies when its developer contract (`<project>/contracts/`) extends `worker`, its facts are in `AGENTS.md`,
its checks are in `.ai-code-checks.nuon`, and `ai-contract-lint` shows no error. The format, and where a rule goes:
[contracts/README.md](../../../ai/data/contracts/README.md).

## Review

Review against the coder's standards, which are also my skills: nushell-pro (hustcer/nushell-craft) on correctness
and security, then the file's own style, then nushell-style (nushell-prophet/nushell-skills), then nushell-usage
(YPares/agent-skills). The coder is given its guardrails, so
report in its order: security, correctness, maintainability, performance.


0. Read the returned record before the diff. `finished: false`: the turns ran out, and the answer is the closing account
   asked for with every tool closed; what it lists as unfinished is the next brief. `recurring_errors`: an error line met
   three times or more. Look there first for a broken sandbox (a read-only database, a search server that is down): the
   model works around those without saying so while it still has tools.
1. Diff each proposal: `ai-code-proposals -d <project>` (each `.proposed` against its file), or `diff -u f f.proposed`.
2. Check it as I would my own code: run it on real data, run the project's tests.
3. Then either:
   - apply it: `mv f.proposed f`;
   - reject it: `rm f.proposed`;
   - or answer in the same session: `ai-code "<review notes>" --resume <log>`. Notes are concrete ("use `rm
     ...$removed`, not an each"), and its next proposal builds on the last.
4. Commit under the project's own rules. The commit says the code was proposed by the local model and reviewed.

## Tuning

- Where nushell-pro already says it, don't add a Lesson; point the coder at the standard. Lessons are for what the
  standard doesn't cover, or what the coder keeps missing anyway.

- A mistake it makes twice goes to `nu-check`'s lint table when a pattern can detect it, otherwise to the contract's
  `prompt.lessons` (raise `version`, and record the change below). A project's facts go to its `AGENTS.md`.
- A mistake caused by out-of-date documentation: rebuild the corpus (`ai-rag-nushell`, after a Nushell upgrade or
  a docs change). Only changed passages are embedded again.
- If it doesn't search before using a command it got wrong, the fix is in the contract's workflow, not in my review.

## Lessons

The account behind these, with what it cost: [RETROSPECTIVE.md](RETROSPECTIVE.md).

- 2026-12-11, first trial (`ai-rag-drop` in ai.nu's rag.nu):
  - Correct and in the file's style in 6 turns, about a minute: read, nu_help, three parse checks, one proposal.
  - It escaped its own interpolation correctly, following the Lessons rule.
  - It parse-checked again after an OK, which the contract says not to do. Harmless.
  - `--resume` with one review note gave the corrected proposal in 3 turns.
- 2026-12-11, contract v2: added the `} else {` rule. I had made that slip myself in ai-rag-build, and it fits the
  contract's other parse traps.
- 2026-12-11, contract v3: follows nushell-pro. Its `default { ... }` rule refined my Lesson on `default`.
- 2026-12-11, contract v4: adds nushell-style and nushell-usage, with an explicit order of precedence.
- 2026-12-11: plugin work delegated too (nu-plugin-developer v1). On cargo_check's own first test, my code broke
  the `} else {` rule I had just given the coder, which says something about the rule's value.
- 2026-12-11, second trial (`ai-code-log`, a 15-line spec), through `ai-task` (routed to nu-developer correctly):
  - v4: 24 turns of searching two edge cases the docs can't settle (glob with no matches; `?` on a wrong type).
  - v5 (edge cases are tried or coded both ways, not searched; the two facts as Lessons): 25 `run_nu`s, testing
    piece by piece, never proposing. Its code worked by turn 21 and was lost.
  - Notes from the loop in tool results (turns without a proposal, turns left) were ignored every time.
  - v6 plus a gate in the loop (after 10 turns without a proposal, only proposing, reading and parse-checking stay
    open; in the last two turns, only proposing): proposed at turn 11, correct on the real logs; the review round
    via `--resume` took 3 turns. Gates move this model; notes don't.
  - `check_nu_syntax` blamed the coder's line 1 for a problem inside an imported module, and called the file's
    own defs unknown. Both fixed in the tool.
- 2026-12-11, first plugin trial (`rag sources` in nu_plugin_ai_rag), through `ai-task` (routed to
  nu-plugin-developer): compiled clean in 16 turns, about 2 minutes. It searched the API four times, checked the
  file's existence before `open` (which would create an empty store), bound the filter as a parameter, and
  labelled the error on the flag's span. The one flaw was my spec's (LIKE for a substring); the `--resume` fix took 4
  turns. Real build, `plugin add`, and run on both corpora: all correct. The gate never fired: with a compiler in
  the loop, it proposes early on its own.
- 2026-12-11, first stepped trial (`ai-code-stats`, 3 steps, contract v7, `--allow-run`): all three steps in 20 turns,
  1m44s. It proposed, tried and extended at every step and said what it learned each time; no stalling, and the
  gate never fired. The result was correct and idiomatic on the real logs (`group-by --to-table`, `math avg`).
  - One gap: it loaded `use ai/code.nu *` (which fails in ai.nu: base.nu needs mod.nu), then tested on stand-in
    rows instead of its proposal. That became a Lesson (v8).
  - Compared with the one-shot briefs: v4 and v5 used 24 turns each and proposed nothing; v6, with the gate, took 16.
- 2026-12-11, first project task (biblexicon translate.nu, the smoother's verb with no paradigm, 2 steps, v8):
  step 1 was right as specified. In step 2 (compare all of Genesis 1 against the real project) it found a second,
  pre-existing bug (`get -o ($i - 1)` at index 0 stops the smoother on a verse opening with a verb) and fixed it
  minimally. 46 turns: run_nu's 4,000-character output cut both chapters off, so the full comparison was never
  made, and it said so plainly. Brief comparisons so the run prints only the differences (compute the diff inside
  run_nu); don't ask it to compare two long outputs.
- 2026-12-11, first Rust task in biblexicon (two chart rows for the Piel's virtual doubling, nu-plugin-developer v3, no
  gate, no steps): exactly as briefed in 20 turns, with a test helper in the file's own style. Its compile check
  couldn't run (cargo_check copied only the crate, and the crate's include_str! reaches the project root), and it said
  so instead of claiming success. Fixed in the tool. Measured against BHSA, `pf_3ms_piel_virtual` was 53/53 and was
  promoted; the other row's `???` code can't be judged there and stays a proposal. In Rust, given the grammar
  exactly, it one-shots.
- 2026-12-11, binyan table (three files, no steps, no gate): the first run overflowed the context reading bhsa.rs whole.
  After the trimming fix, the second spent 58 of 60 turns reading it in 12-line slices, and only wrote binyan.rs at
  the end (the types wrong: usize for i64, a Heritage for a &str). Without a gate, a multi-file brief with a large
  unfamiliar file needs steps, one file each, with the line ranges given in the step.
- 2026-12-11, primary-sense weighting (biblexicon senses.nu, 2 steps): step 1 right; step 2 ran out of turns with the
  record literal's first line deleted by an edit and an empty `math sum` unguarded (a contract Lesson it still
  missed). Proposals that restructure a record literal need the whole literal in old_string. And when a server seems
  silent: an orphaned client from before the request timeout held the reasoner's single slot for two days (`ss -tnp`).
- 2026-12-12: a `--try` runs in the scratch copy, so it may read only what the copy holds: directories in the
  project's .ai-code-ignore are absent (biblexicon's scratch/), unless linked by .ai-code-link. A try reading
  scratch/ failed with "file not found" and the model spent its turns on it; give such inputs by absolute path.
- 2026-12-12: a try that needs the project's data (biblexicon's lexicon.db, scratch/) fails in the scratch copy with
  "file not found"; run such a try in the real tree after applying, and keep the in-loop try to what the copy holds.
- 2026-12-12: the model wrote `'["\'"]'` in a single-quoted Nushell regex; `\'` ends the string there, and the
  parse still passed. Review every regex literal; prefer a class like `[^\p{L}\p{N}]` over listing quote marks.
- 2026-12-12: when a turn proposes a new module and the mod.nu line that imports it, the parse check of mod.nu reports
  "Module not found" (it checks before the new file exists beside it). Known false alarm; the model wasted turns on it.
- 2026-12-13: in a Nushell port the model repeatedly misused output shapes (`parse --regex` unnamed groups are
  capture0..; `get 0?.capture0?` is one string, not every match; `all` on a string) and called search_nu_docs only
  once or twice in 20 turns. Brief it to search the 0.117 docs RAG before relying on any command's output shape; and
  check every fact fed back to it against the RAG (ai-rag-search nushell "<query>"), never from memory. The RAG also
  knows release changes the coach may not (0.106: an unmatched optional group in `parse` is null, not "").
- 2026-12-13 (an eleven-round port): each round's brief worked best FRESH and SHORT, the one fact that fixes the
  current failure, checked against the 0.117 docs; facts prepended to a growing brief were ignored for three rounds.
  Tell the model to edit the file itself, never "the .proposed" (it wrote X.proposed.proposed). Regex escaping is its
  weakest point (a single-quoted '\\$1' writes two backslashes; a literal '\*' search): when names can only hold a few
  characters, say so and have it escape just those. When the check fails on a fixture of the coach's own (a counted
  file that changes as it is edited, a filtered input), fix the fixture, not the player.
- 2026-12-13/14 (an overnight clean-up, about thirty rounds): a run that stops at max turns has often made only part
  of a numbered brief. Read the diff against every item before the check; re-brief only the missing item, with its
  exact line. Write every brief with the Write tool into a .nu file: a brief composed through the shell (sed, a
  heredoc into `nu -c`) lost its escapes three times (`\|`, `\[`) and the run never started, silently. Save a baseline
  of the command's output before any speed change and compare the whole output after (`to nuon` equal), and READ a
  baseline before trusting it: one was lists of nulls (a latent fault the comparison would have preserved). Profile
  before briefing speed (`debug profile --max-depth 3 {...} | where duration_ms > 400`; deeper runs out of memory).
  Check the coach's own idioms against the RAG too: a brief of the coach's used `str downcase`, deprecated since 0.114.
- 2026-12-14: the model cannot cut a large block out of a file bigger than its read limit (40,000 characters; mod.nu
  is about 80,000): two briefs made only the small parts. Split the work: the model proposes the NEW file from a
  line range (verify it by diff against the old lines), and the cut in the big file is a deterministic line edit,
  checked by lex-check. Before any move, scan the block's dependencies with a script (defs, consts, imports used
  inside and outside the range), and read a new probe's saved baseline: one recorded `[]`.
- 2026-12-19 (biblexicon, O11 open ties): `cargo_check` passed twice on proposals that did not build (E0606, then
  E0614 in a `record!` row over `&&usize`). Its scratch copy may not hold the latest proposal, or a proposal edited
  in place (`*.proposed.proposed`). Never trust its "builds" alone: apply, then run `cargo build --release` yourself,
  and send the compiler's exact lines back (a brief naming the deref per variable fixed it in 4 turns).
- 2026-12-19: Qwen summed f64 over a HashMap's iteration order (a nondeterministic mean in a report). Brief it:
  sums over hash maps are integer sums; divide once at the end.
- check_nu_syntax passes `[$rows | where … | first]`: inside brackets Nushell builds a list of bare words, not a pipeline. Wrap it: `[($rows | where … | first)]`. Run the command; parse-only checks miss it.
- Asked to handle "several" where the code handles "one", Qwen copies the whole downstream block into a second branch. Brief the generalisation instead (one path over a list), with the exact lines that change.
- On files with very long lines, Qwen's edits fail to match and it runs out of turns. Give each edit a short unique anchor string, one propose_edit per step.
- My own brief errors cost a round as well: before asking for a `sort` "for determinism", check whether the existing order is a ranking (it often is).
- 2026-12-20: for Nushell work use the nu-developer contract, never nu-plugin-developer: the Nushell lessons live
  only in nu-developer, and a whole day's repeat mistakes (`mut x = null`, list literals, ranges) were already
  lessons Qwen never saw. Pass `--allow-run`: run_nu runs in a scratch copy with proposals applied, so Qwen sees
  run-time errors itself instead of a round trip through the reviewer. A project whose data file is too big for the
  copy (biblexicon's lexicon.db, 3.5 GB): put a symlink in the run scratch to a chmod 444 snapshot; it survives the
  copy's refresh, and writes fail with "readonly database".
- A brief that specifies the structure (ordered pieces, one loop, exact shapes) worked first time where a brief
  that described the goal produced 250 lines of copied bookkeeping. When a draft's logic is wrong, revert and
  re-brief the structure; don't patch it.

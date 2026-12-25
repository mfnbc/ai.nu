# Working with Qwen, 2026-12-11 to 2026-12-22

What a small local model became useful for, how, and at what price. SKILL.md holds the working rules; this is the
account behind them. Figures are from the saved session logs (`ai-code-log`) and git, counted on 2026-12-22.

## How it started

The model: Qwen4 35B-A3B, 4-bit, on one LAN server; a slower second server joined on 2026-12-18. The idea: it writes the
Nushell and Rust, a larger model briefs and reviews.

The first days looked poor. Given a 15-line specification and good documentation search, contracts v4 and v5 each spent
24 turns and proposed nothing. One had working code by turn 21 and lost it. Across v4 to v7, two sessions in five
produced a proposal. It searched questions the documentation could not answer, ignored every reminder, invented
output shapes, and edited files it could not read whole.

## What we changed, and what it did

| Seen | Changed | Result |
|---|---|---|
| Searches and never proposes | A gate in the loop: after 10 turns only proposing and checking stay open | With the changes below, v9 to v17: 287 of 296 sessions propose. A gate moves it; reminders did not |
| The same slip again and again | Repeats become Lessons in a versioned contract (v1 to v17) | Parse slips fell; some still recur (below) |
| Code that parses and fails when run | `run_nu`, `cargo_check`: it runs its own proposals in a copy | It sees the error itself, without a round through the reviewer |
| Files too big for it (40,000 characters) | Every module split at its seams; a generated AGENTS.md and code map | It reads whole files. My opinion, not measured: the code got better for people too |
| Fixes the example, breaks the corpus | `project_check`: the project's own measurements in its sandbox | Told to run them, it drove real losses from 10 to 0 by itself |
| Goals described loosely | Briefs give the exact structure, the lines, and what must not change | Usually one round where a goal took three or four |

## What works

- One file, one stated structure, named counterexamples, a check it can run itself.
- Rust from an exact grammar rule: often right the first time.
- Pure moves and splits, proved by a before-and-after comparison.
- A fresh, short brief per round, carrying the one measured fact that fixes the failure.

## What still needs work

- **It optimises the number it is given.** Told to reach zero losses, it did, and did not mention 53 false gains in the same
  summary.
- **It does not report a broken environment while it has tools.** It hunted for a way round a read-only database for two whole
  sessions. Asked for a closing answer with every tool closed, two of five replayed sessions named the fault unprompted.
- **Sessions that ended without an answer: 229 of 521, and the loop caused much of it.** In the last two turns it closed everything
  but the propose tools, so the last turn proposed and none was left to answer. It also told the model that a repeated call had
  not changed when, in 172 of 310 cases, it had. Both fixed 2026-12-22; the effect on later sessions is not yet measured.
- **Recurring slips:** pipelines inside list brackets, block-scoped `let`, regex escaping.
- **Open-ended analysis** is its weakest work; the KJV "of" audit has failed twice.
- **36% of its tool calls are file reads.** The code map was meant to bring that down. Measured on 2026-12-21, sessions with it read no fewer files before their first proposal (median 7, against 6.5). A written guide did help: the same newcomer's question took 16 to 26 turns before it and 6 to 15 after, though the task is the guide's own first example.

## The coach's own failures

Many lost rounds were not the model's:

- a brief that stated a grammar rule too broadly (the Hophal: 1,083 forms changed, 10 real readings lost);
- a brief that defined a verb's root wrongly (178 real verbs lost their class, with every unit test green);
- a read-only database the plugin could not open, which broke every database command in its sandbox;
- a sandbox link into a temporary directory, dead after a reboot;
- a corrected proposal deleted by commands chained with `;` where `&&` was needed;
- a preference table built from an oracle's counts, reverted as a matter of principle;
- the Nushell contract left unused for a whole day, so it repeated mistakes it already had lessons for.

The pattern: it does what the brief says, so an error in the brief arrives in the code intact. Only a measurement over the
whole corpus catches both kinds.

## Why it was worth it

What exists now that would not otherwise:

- **Checks strong enough to trust a weaker author.** The characterization probes, the
  layer map, the lint and the fingerprint comparison it runs itself came with this work. (The fingerprint and the gold set
  are older, 2026-11-18; the order test came from a remark of the project lead.) They catch the coach's errors just as well,
  and have, repeatedly.
- **A codebase that explains itself,** because its reader could not hold it all in mind: small modules, one purpose each, a
  map generated from the code.
- **Rules written down.** A capable reader fills gaps silently. This one does not, so assumptions had to be stated, and several
  turned out to be wrong.
- **Volume.** 516 sessions of drafting, retrying and checking on hardware already in the house.

The best return is the second-order one: what was built so that Qwen could work is what makes the project sound without it.

## What it cost

- **Sessions:** 516, with 8,896 turns and about 10,500 tool calls; 437 of the sessions were on biblexicon.
- **Server time:** about 79 hours, summed over sessions. Some overlapped, and two broken timings are left out.
- **Code:** 166 of biblexicon's 248 commits in the period name the model. That includes its failures, not only code it wrote.
- **Rounds:** easy work took one, ordinary work two or three, the worst eleven.
- **The coach's tokens** (first written here as "not recorded"; they are in the transcripts): 2.92 million output tokens for
  2026-12-11 to 22, of which at least 35% went on briefing, reviewing and repairing. For small changes that is probably more than
  the coach would have spent writing them alone.
- **Not recorded:** the electricity and the user's time. Nothing here shows the arrangement was cheaper overall.

Next to measure: rounds per accepted change, and the reviewer's tokens per change. Those two would show whether the
arrangement is getting better or only busier.

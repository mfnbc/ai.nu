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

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

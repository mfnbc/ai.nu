# Contracts: the model's side of a task as a TOML file, the nu-agent model (github.com/mfnbc/nu-agent,
# docs/CONTRACTS.md): a role, an action scope (the verb, what it returns), the shapes in and out, and the prompt.
#
# The contracts belong to their projects: each project carries its own (`<project>/contracts/*.toml`, or wherever it
# says with --dir) as it carries its skills, and a contract improves by a new version, never by an edit that loses
# the old answers' meaning: every answer records the contract's name and version. ai.nu holds the means to make and
# use them (load, check, the answer's JSON schema, install as a prompt, ask), and only the contracts that are about
# ai.nu's own work (ai/data/contracts: coding under review), found after a project's own.
#
# Verbs: `Enrich`, a record in, the declared fields filled (`returns = "fields"`: only those; `"record"`: the record
# echoed with them), checked against the declared enums and types (ai-contract-ask); `Investigate` and `Enact`, a task
# run as a tool loop (ai-code); `Decide`, a record in, typed questions answered by a System One model (decide.nu:
# the state the declared fields, the questions with their answers, a threshold per question; ai-contract-decide).
# ai-task takes a task, picks the contract (or is told it) and runs it.
#
# Who answers: a purpose (--purpose finder, ai-purpose lists them), or a server and model given per call (--url,
# --model), held in memory and never written to the provider table.

use sqlite.nu *
use base.nu [ai-req ai-send]
use decide.nu [ai-noul ai-choice ai-score ai-decide]
use data.nu [session upsert-prompt]

# The directory a contract is looked for in: --dir, else $env.AI_CONTRACTS, else ./contracts.
def contract-dir [dir?: string] {
    $dir | default ($env.AI_CONTRACTS? | default 'contracts') | path expand
}

# ai.nu's own contracts, found after the project's.
const BUILTIN = (path self data/contracts)

# Where contracts are looked for, in order: --dir (else $env.AI_CONTRACTS, else ./contracts), then ai.nu's own.
export def contract-dirs [dir?: string] { [(contract-dir $dir) $BUILTIN] | uniq | where {|d| $d | path exists } }

# A contract by name (rate-reading → <dir>/rate_reading.toml) or by path.
export def ai-contract-load [name: string, --dir: string] {
    let file = $"($name | str replace -a '-' '_').toml"
    # the project's contract first, then ai.nu's own of that name
    let p = if ($name | str ends-with '.toml') { $name | path expand } else {
        contract-dirs $dir | each {|d| $d | path join $file } | where {|f| $f | path exists } | get -o 0 | default (contract-dir $dir | path join $file)
    }
    if not ($p | path exists) { error make {msg: $"no contract ($name) at ($p)"} }
    let c = open $p
    for k in [metadata action] {
        if ($c | get -o $k) == null { error make {msg: $"contract ($p) has no [($k)]"} }
    }
    # Enrich: one answer per record (ai-contract-ask); Investigate and Enact: a tool loop (ai-code); Decide: typed
    # questions (ai-contract-decide), which have no prompt
    if $c.action.verb not-in [Enrich Investigate Enact Decide] {
        error make {msg: $"contract ($c.metadata.name): verb ($c.action.verb) is not built \(Enrich, Investigate, Enact and Decide are\)"}
    }
    if $c.action.verb == 'Decide' {
        if ($c.questions? | default {} | is-empty) { error make {msg: $"contract ($p) is Decide and has no [questions.<id>]"} }
    } else if ($c | get -o prompt) == null { error make {msg: $"contract ($p) has no [prompt]"} }
    $c | insert path $p
}

# The contracts that can be used here: the project's (--dir, $env.AI_CONTRACTS or ./contracts), then ai.nu's own; a
# project's contract shadows ai.nu's of the same name.
export def ai-contract-list [--dir: string] {
    contract-dirs $dir | each {|d| glob ($d | path join '*.toml') | each {|p|
        let c = open $p
        {name: $c.metadata.name, version: $c.metadata.version, verb: $c.action.verb, domain: ($c.role?.domain? | default ''),
         description: $c.metadata.description, from: (if $d == $BUILTIN { 'ai.nu' } else { $d }), path: $p}
    } } | flatten | uniq-by name
}

# Contract names, for completion.
export def cmpl-contract [] { ai-contract-list | each {|c| {value: $c.name, description: $"($c.verb): ($c.description)"} } }

# The contract as a prompt record (the prompt table: name, system, template, placeholder, description).
export def ai-contract-prompt [c: record] {
    {name: $c.metadata.name, system: $c.prompt.system, template: ($c.prompt.template? | default '{{}}'),
     placeholder: '[]', description: $"($c.metadata.description) \(contract v($c.metadata.version)\)"}
}

# Put a contract into the prompt table, so a person can run it by hand: `{...} | to json | ai-do <name>`.
export def ai-contract-install [name: string, --dir: string] {
    let rec = ai-contract-prompt (ai-contract-load $name --dir $dir)
    $rec | upsert-prompt | ignore
    $"installed ($rec.name): ai-do ($rec.name)"
}

# Whether an answer has the contract's shape: the problems, empty when it does.
export def ai-contract-check [c: record, input: record, out: record] {
    let fill = $c.schema?.fill? | default {}
    let missing = $fill | columns | where {|k| ($out | get -o $k) == null } | each {|k| $"missing ($k)" }
    let bad_enum = $fill | transpose k spec
        | where {|f| ($f.spec.enum? | default null) != null and ($out | get -o $f.k) != null and ($out | get $f.k) not-in $f.spec.enum }
        | each {|f| $"($f.k): '($out | get $f.k)' not one of ($f.spec.enum | str join ', ')" }
    let bad_type = $fill | transpose k spec | where {|f| ($out | get -o $f.k) != null } | each {|f|
        let d = $out | get $f.k | describe
        match ($f.spec.type? | default (if ($f.spec.enum? | default null) != null { 'string' } else { '' })) {
            'string' => (if $d != 'string' { $"($f.k): not a string" }),
            'array' => (if not ($d =~ '^(list|table)') { $"($f.k): not a list" }),
            _ => null
        }
    } | compact
    let extra = $out | columns | where {|k| $k not-in ($fill | columns) and $k not-in ($input | columns) } | each {|k| $"extra key ($k)" }
    # a record echoed back must keep the input as it came
    let altered = if ($c.action.returns? | default 'fields') == 'record' {
        $input | columns | where {|k| ($out | get -o $k) != ($input | get $k) } | each {|k| $"altered input ($k)" }
    } else { [] }
    [$missing $bad_enum $bad_type $extra $altered] | flatten
}

# The answer's JSON schema, from the declared fields, for a contract that returns only them (`[action] constrain`,
# default true): the server holds the model to it. A record echoed back is not constrained (its keys are the input's).
export def ai-contract-schema [c: record] {
    let fill = $c.schema?.fill? | default {}
    if ($c.action.returns? | default 'fields') != 'fields' or not ($c.action.constrain? | default true) or ($fill | is-empty) { return null }
    let props = $fill | transpose k spec | reduce -f {} {|f, acc| $acc | insert $f.k (field-schema $f.spec) }
    {type: object, properties: $props, required: ($fill | columns), additionalProperties: false}
}

# One declared field as JSON schema: a string (with its enum), or an array of records (`items`: field name to spec,
# each required), with at most `max_items`.
def field-schema [spec: record] {
    let t = $spec.type? | default string
    if $t == 'array' {
        let items = $spec.items? | default {}
        let inner = if ($items | is-empty) { {type: string} } else {
            {type: object, properties: ($items | transpose k v | reduce -f {} {|i, acc| $acc | insert $i.k (field-schema $i.v) }),
             required: ($items | columns), additionalProperties: false}
        }
        {type: array, items: $inner} | if ($spec.max_items? | default null) != null { insert maxItems $spec.max_items } else { $in }
    } else if ($spec.enum? | default null) != null { {type: string, enum: $spec.enum} } else { {type: $t} }
}

# The session a batch is asked in: a purpose's, or one built in memory for a server and model given per call (the
# model table's thinking switch applied when it knows the model; thinking off by default: a judgment, not an essay).
def batch-session [purpose?: string, url?: string, model?: string, temperature?: float] {
    if ($purpose | is-not-empty) {
        let s = session -u $purpose
        if $temperature != null { $s | upsert temperature $temperature } else { $s }
    } else {
        if ($url | is-empty) or ($model | is-empty) { error make {msg: "--purpose, or --url and --model, are required"} }
        let caps = sqlx $"select * from model where name = (Q $model)" | get -o 0 | default {has_thinking: 1, can_disable: 1, reasoning_effort: ''}
        {id: $env.AI_SESSION, provider: 'per-call', model: $model, baseurl: $"($url)/v1", api_key: 'none', adapter: 'openai',
         temperature: ($temperature | default 0.0), has_fn: 0, has_thinking: $caps.has_thinking, can_disable: $caps.can_disable,
         reasoning_effort: ($caps.reasoning_effort? | default '')}
    }
}

# One ask, tried up to three times: two processes writing the history at the same moment can lock its database, and
# the lock is the asker's, not the model's.
def ask-once [s: record, max_tokens: int, a: record] {
    try {
        let req = null | ai-req $s | ai-req $s -r system $a.system
            | if $max_tokens > 0 { upsert max_tokens $max_tokens } else { $in }
            # a declared shape rides on the request as a JSON schema: the server constrains the answer to it
            | if ($a.schema? | default null) != null {
                upsert response_format {type: json_schema, json_schema: {name: answer, strict: true, schema: $a.schema}}
            } else { $in }
        let r = $a.user | ai-send -s $s --req $req --oneshot --quiet --tag ($a.tag? | default 'ai-ask-batch')
        {content: ($r.result.content | default ''), reason: ($r.result.reason? | default ''), error: ''}
    } catch {|e| {content: '', reason: '', error: ($e.msg + ' :: ' + ($e.debug | str substring 0..900))} }
}

# Ask a batch of questions, each in a fresh one-shot exchange: a list of {system, user, tag?, schema?} in (schema: a
# JSON schema the answer is constrained to), a list of {content, reason, error, model} out, in order.
# model: the one the session asked, after any fallback.
export def ai-ask-batch [
    --purpose(-u): string@cmpl-purpose
    --url: string
    --model: string
    --temperature: float
    --max-tokens: int = 0
] {
    let asks = $in
    let s = batch-session $purpose $url $model $temperature
    let max_tokens = if $max_tokens > 0 { $max_tokens } else { $s.max_tokens? | default 0 }
    $asks | each {|a|
        mut r = ask-once $s $max_tokens $a
        mut n = 1
        while $r.error != '' and $n < 3 { sleep (2sec * $n); $r = ask-once $s $max_tokens $a; $n += 1 }
        $r | upsert model $s.model
    }
}

# A model's answer as JSON: the last fenced block that parses (a model may answer, think aloud, and answer again),
# else the whole answer without its fences, else its outermost braces; {} where nothing parses.
export def ai-json [] {
    let raw = $in | default ''
    let is_rec = {|v| $v | describe | str starts-with 'record' }
    let fenced = $raw | split row '```' | enumerate | where {|x| $x.index mod 2 == 1 } | get item
        | each {|b| let t = $b | str replace -r '^json\s*' '' | str trim; try { $t | from json } catch { null } }
        | where {|v| do $is_rec $v }
    if ($fenced | is-not-empty) { return ($fenced | last) }
    let c = $raw | str replace -ra '^\s*```(?:json)?\s*' '' | str replace -ra '\s*```\s*$' '' | str trim
    let whole = try { $c | from json } catch { null }
    if (do $is_rec $whole) { return $whole }
    let a = $c | str index-of '{'
    let b = $c | str index-of -e '}'
    let inner = if $a >= 0 and $b > $a { try { $c | str substring $a..$b | from json } catch { null } } else { null }
    if (do $is_rec $inner) { $inner } else { {} }
}

# Ask under a contract: records in, one answer per record out, in order:
# {input, out (the filled fields), problems, error, raw (the answer, when it has problems), contract, version,
#  constrained}.
export def ai-contract-ask [
    name: string
    --dir: string
    --purpose(-u): string@cmpl-purpose
    --url: string
    --model: string
    --temperature: float = 0.0
    --max-tokens: int = 600
    --tag: string = ''
] {
    let records = $in
    let c = ai-contract-load $name --dir $dir
    if $c.action.verb != 'Enrich' { error make {msg: $"contract ($name) is ($c.action.verb): ask it with ai-code, not ai-contract-ask"} }
    let fields = $c.schema?.fill? | default {} | columns
    let tag = if ($tag | is-empty) { $"contract ($c.metadata.name) v($c.metadata.version)" } else { $tag }
    let schema = ai-contract-schema $c
    let answers = $records
        | each {|r| {system: $c.prompt.system, user: ($r | to json -r), tag: $tag, schema: $schema} }
        | ai-ask-batch --purpose $purpose --url $url --model $model --temperature $temperature --max-tokens $max_tokens
    $records | zip $answers | each {|p|
        let raw = $p.1.content | ai-json
        let out = if ($c.action.returns? | default 'fields') == 'fields' {
            $raw | select -o ...$fields | transpose k v | where v != null | reduce -f {} {|x, acc| $acc | insert $x.k $x.v }
        } else { $raw }
        let problems = if $p.1.error != '' { [] } else { ai-contract-check $c $p.0 $raw }
        {input: $p.0, out: $out, problems: $problems, error: $p.1.error,
         raw: (if ($problems | is-not-empty) { $p.1.content } else { null }),
         contract: $c.metadata.name, version: $c.metadata.version, constrained: ($schema != null)}
    }
}

# A Decide contract on the records piped in: each record's state (the fields [state] names, else the whole record) put to
# a System One model with the contract's questions; per record {input, answers, decided, open, contract, version}.
# `decided` is each question's answer where its confidence reaches the question's `threshold` (a noul: true at p >=
# threshold, false at p <= 1 - threshold; a choice: its label at a top probability >= threshold); a question below its
# threshold is null in `decided` and named in `open`, for a reasoner. A score is a value, never decided.
export def ai-contract-decide [
    name: string
    --dir: string
    --purpose(-u): string@cmpl-purpose   # default: the contract's action.purpose, else `decider`
] {
    let records = $in
    let c = ai-contract-load $name --dir $dir
    if $c.action.verb != 'Decide' { error make {msg: $"contract ($name) is ($c.action.verb): ai-contract-decide asks Decide contracts"} }
    let qs = ($c.questions | transpose id q | each {|x| {id: $x.id, q: $x.q, threshold: ($x.q.threshold? | default 0.9),
        built: (match $x.q.type {
            'noul' => (ai-noul $x.q.question $x.q.yes $x.q.no)
            'choice' => (ai-choice $x.q.question $x.q.answers)
            'score' => (ai-score $x.q.question $x.q.levels)
            _ => (error make {msg: $"contract ($name): question ($x.id) has type ($x.q.type): noul, choice or score"})
        })} })
    let fields = ($c.state?.fields? | default [])
    let states = ($records | each {|r| if ($fields | is-empty) { $r } else { $r | select -o ...$fields } })
    let answers = ($states | ai-decide ($qs | reduce -f {} {|q, acc| $acc | insert $q.id $q.built }) --purpose ($purpose | default ($c.action.purpose? | default 'decider')))
    $records | zip $answers | each {|p|
        let decided = ($qs | reduce -f {} {|q, acc| let a = ($p.1 | get $q.id)
            $acc | insert $q.id (match $q.q.type {
                'noul' => (if $a >= $q.threshold { true } else if $a <= (1 - $q.threshold) { false } else { null })
                'choice' => (if ($a.probabilities | get $a.choice) >= $q.threshold { $a.choice } else { null })
                _ => null
            }) })
        {input: $p.0, answers: $p.1, decided: $decided,
         open: ($qs | where {|q| $q.q.type != 'score' and ($decided | get $q.id) == null } | get id),
         contract: $c.metadata.name, version: $c.metadata.version}
    }
}

def cmpl-purpose [] {
    sqlx 'select name, model, description from purpose' | each {|x| {value: $x.name, description: $x.model} }
}

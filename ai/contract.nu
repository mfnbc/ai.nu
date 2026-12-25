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
# A contract may extend another (`metadata.extends`); the file's form and what is inherited: ai/data/contracts/README.md.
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

const VERBS = [Enrich Decide Investigate Enact]
const FIELD_TYPES = [string number integer boolean array]

# The file of a contract by name (rate-reading → rate_reading.toml) in the directories given, or by path; null if none.
def contract-file [name: string, dirs: list<string>] {
    if ($name | str ends-with '.toml') { [($name | path expand)] } else {
        $dirs | each {|d| $d | path join $"($name | str replace -a '-' '_').toml" }
    } | where {|f| $f | path exists } | get -o 0
}

# A contract's file with what it extends merged in, and its `lineage`, root first. `below`: the contracts that led here
# ({name, path}), to name the chain in an error and to notice a circle.
def resolve-contract [p: string, dirs: list<string>, below: list = []] {
    let c = open $p
    if ($c | get -o metadata) == null { error make {msg: $"contract ($p) has no [metadata]"} }
    let name = $c.metadata.name? | default ($p | path parse | get stem)
    let chain = $below | append {name: $name, path: $p}
    let arrows = {|names| $names | str join ' → ' }
    if $p in ($below | get -o path | default []) { error make {msg: $"contracts extend each other in a circle: (do $arrows $chain.name)"} }
    let label = $"($name) v($c.metadata.version? | default '?')"
    let extends = $c.metadata.extends? | default ''
    if $extends == '' { return ($c | upsert lineage [$label]) }
    let file = contract-file $extends $dirs
    if $file == null { error make {msg: $"contract ($name) extends ($extends), which is not found: (do $arrows ($chain.name | append $extends))"} }
    let parent = resolve-contract $file $dirs $chain
    extend-contract $parent $c | upsert lineage ($parent.lineage | append $label)
}

# A child on its parent: the prompt, lessons, standards and tools add up, any other key of role, action and prompt is
# the child's where it has one, and any other section (schema, state, questions) is the child's whole.
def extend-contract [parent: record, child: record] {
    let own = {|section, key| [$parent $child] | each {|c| $c | get -o $section | default {} | get -o $key } | compact }
    let sections = [role action prompt] | reduce -f {} {|k, acc|
        $acc | insert $k (($parent | get -o $k | default {}) | merge ($child | get -o $k | default {}))
    }
    let tools = do $own action tools | flatten | uniq
    let lessons = do $own prompt lessons | flatten | uniq
    let system = do $own prompt system | str trim | where $it != '' | str join "\n\n"
    let standards = [$parent $child] | each {|c| $c.standards? | default [] } | flatten | uniq
    # what neither has stays absent, so the loaded contract is judged as one written whole
    let merged = $sections
        | if ($tools | is-not-empty) { upsert action.tools $tools } else { $in }
        | if ($lessons | is-not-empty) { upsert prompt.lessons $lessons } else { $in }
        | if $system != '' { upsert prompt.system $system } else { $in }
        | insert standards $standards
        | transpose k v | where {|x| $x.v | is-not-empty } | reduce -f {} {|x, acc| $acc | insert $x.k $x.v }
    $parent | reject -o metadata | merge $child | merge $merged
}

# A contract by name (rate-reading → <dir>/rate_reading.toml) or by path, with what it extends merged in, its `path`
# and its `lineage` (["worker v1" "nu-developer v19"], root first).
export def ai-contract-load [name: string, --dir: string] {
    # the project's contract first, then ai.nu's own of that name
    let dirs = contract-dirs $dir
    let p = contract-file $name $dirs
    if $p == null {
        let wanted = if ($name | str ends-with '.toml') { $name | path expand } else { contract-dir $dir | path join $"($name | str replace -a '-' '_').toml" }
        error make {msg: $"no contract ($name) at ($wanted)"}
    }
    # one given by path finds its parent beside it first: the caller may not say the directory again
    let c = resolve-contract $p (if ($name | str ends-with '.toml') { $dirs | prepend ($p | path dirname) | uniq } else { $dirs })
    if ($c | get -o action) == null { error make {msg: $"contract ($p) has no [action]"} }
    # Enrich: one answer per record (ai-contract-ask); Investigate and Enact: a tool loop (ai-code); Decide: typed
    # questions (ai-contract-decide), which have no prompt
    let verb = $c.action.verb? | default ''
    if $verb not-in $VERBS {
        error make {msg: $"contract ($c.lineage | last): verb '($verb)' is not built \(($VERBS | str join ', ') are\)"}
    }
    if $verb == 'Decide' {
        if ($c.questions? | default {} | is-empty) { error make {msg: $"contract ($p) is Decide and has no [questions.<id>]"} }
    } else if ($c | get -o prompt) == null { error make {msg: $"contract ($p) has no [prompt]"} }
    $c | insert path $p
}

# The contracts that can be used here: the project's (--dir, $env.AI_CONTRACTS or ./contracts), then ai.nu's own; a
# project's contract shadows ai.nu's of the same name.
export def ai-contract-list [--dir: string] {
    let dirs = contract-dirs $dir
    $dirs | each {|d| glob ($d | path join '*.toml') | each {|p|
        # verb and domain may be the parent's; a contract whose parent is missing is still listed (ai-contract-lint says why)
        let c = try { resolve-contract $p $dirs } catch { open $p }
        # `abstract` is the contract's own (metadata is not inherited): a child of an abstract contract is not abstract
        {name: ($c.metadata?.name? | default ($p | path parse | get stem)), version: ($c.metadata?.version? | default ''), verb: ($c.action?.verb? | default ''), domain: ($c.role?.domain? | default ''),
         description: ($c.metadata?.description? | default ''), abstract: ($c.metadata?.abstract? | default false), from: (if $d == $BUILTIN { 'ai.nu' } else { $d }), path: $p}
    } } | flatten | uniq-by name
}

# Contract names, for completion.
export def cmpl-contract [] { ai-contract-list | each {|c| {value: $c.name, description: $"($c.verb): ($c.description)"} } }

# The prompt's text: the system prompt, then the lessons, a line each.
export def ai-contract-system [c: record] {
    let system = $c.prompt.system? | default ''
    let lessons = $c.prompt.lessons? | default []
    if ($lessons | is-empty) { return $system }
    [($system | str trim --right) (["Lessons:"] | append ($lessons | each {|l| $"- ($l | str trim)" }) | str join "\n")]
        | where $it != '' | str join "\n\n"
}

# The contract as a prompt record (the prompt table: name, system, template, placeholder, description).
export def ai-contract-prompt [c: record] {
    {name: $c.metadata.name, system: (ai-contract-system $c), template: ($c.prompt.template? | default '{{}}'),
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
    let shape = $fill | transpose k spec | each {|f| value-problems $c.metadata.name $f.k $f.spec ($out | get -o $f.k) } | flatten
    let extra = $out | columns | where {|k| $k not-in ($fill | columns) and $k not-in ($input | columns) } | each {|k| $"extra key ($k)" }
    # a record echoed back must keep the input as it came
    let altered = if ($c.action.returns? | default 'fields') == 'record' {
        $input | columns | where {|k| ($out | get -o $k) != ($input | get $k) } | each {|k| $"altered input ($k)" }
    } else { [] }
    [$shape $extra $altered] | flatten
}

# What is wrong with one value under its field spec, inside arrays too; `at` is its place (recognitions[0].closest).
def value-problems [contract: string, at: string, spec: any, value: any] {
    let t = field-type $contract $at $spec
    if $value == null { return [$"missing ($at)"] }
    let d = $value | describe
    let fits = match $t {
        'string' => ($d == 'string'),
        'number' => ($d in [int float]),
        'integer' => ($d == 'int'),
        'boolean' => ($d == 'bool'),
        'array' => ($d =~ '^(list|table)'),
    }
    if not $fits { return [$"($at): not (if $t in [array integer] { 'an' } else { 'a' }) ($t)"] }
    if $t != 'array' {
        let enum = $spec.enum? | default null
        return (if $enum != null and $value not-in $enum { [$"($at): '($value)' not one of ($enum | str join ', ')"] } else { [] })
    }
    let one = item-spec $spec
    $value | enumerate | each {|x|
        let here = $"($at)[($x.index)]"
        if $one != null { value-problems $contract $here $one $x.item } else if not ($x.item | describe | str starts-with 'record') {
            [$"($here): not a record"]
        } else {
            $spec.items | transpose k v | each {|i| value-problems $contract $"($here).($i.k)" $i.v ($x.item | get -o $i.k) } | flatten
                | append ($x.item | columns | where {|k| $k not-in ($spec.items | columns) } | each {|k| $"extra key ($here).($k)" })
        }
    } | flatten
}

# The answer's JSON schema, from the declared fields, for a contract that returns only them (`[action] constrain`,
# default true): the server holds the model to it. A record echoed back is not constrained (its keys are the input's).
export def ai-contract-schema [c: record] {
    let fill = $c.schema?.fill? | default {}
    # built even where it is not sent, so that a type the check cannot judge fails before the model is asked
    let props = $fill | transpose k spec | reduce -f {} {|f, acc| $acc | insert $f.k (field-schema $c.metadata.name $f.k $f.spec) }
    if ($c.action.returns? | default 'fields') != 'fields' or not ($c.action.constrain? | default true) or ($fill | is-empty) { return null }
    {type: object, properties: $props, required: ($fill | columns), additionalProperties: false}
}

# A field's type (string where it gives none); an error where it is not one of FIELD_TYPES: the server would be sent an
# invalid schema.
def field-type [contract: string, field: string, spec: any] {
    let t = if ($spec | describe | str starts-with 'record') { $spec.type? | default 'string' } else { $spec }
    if $t not-in $FIELD_TYPES {
        error make {msg: $"contract ($contract): field ($field) has type ($t | to nuon): ($FIELD_TYPES | str join ', ') are the types"}
    }
    $t
}

# The spec of an array's items when they are plain values: `items = {type = "integer"}` or `{enum = [...]}`, strings
# where it says nothing; null when `items` names the fields of a record.
def item-spec [spec: record] {
    let items = $spec.items? | default {}
    if ($items | is-empty) { {type: string} } else if ($items.type? | describe) == 'string' or ($items.enum? | describe | str starts-with 'list') { $items } else { null }
}

# One declared field as JSON schema: a plain type (with its enum), or an array of plain values or of records (`items`:
# field name to spec, each required), with at most `max_items`.
def field-schema [contract: string, field: string, spec: any] {
    let t = field-type $contract $field $spec
    if $t == 'array' {
        let one = item-spec $spec
        let inner = if $one != null { field-schema $contract $"($field).items" $one } else {
            {type: object, properties: ($spec.items | transpose k v | reduce -f {} {|i, acc| $acc | insert $i.k (field-schema $contract $"($field).items.($i.k)" $i.v) }),
             required: ($spec.items | columns), additionalProperties: false}
        }
        {type: array, items: $inner} | if ($spec.max_items? | default null) != null { insert maxItems $spec.max_items } else { $in }
    } else if ($spec.enum? | default null) != null { {type: $t, enum: $spec.enum} } else { {type: $t} }
}

# What is wrong with a contract, or with all of a directory's (--dir, $env.AI_CONTRACTS or ./contracts; ai.nu's own
# where there is none): {contract, level, problem}. An error keeps it from working; a warning costs quality or tokens.
export def ai-contract-lint [name?: string@cmpl-contract, --dir: string] {
    if $dir != null and not ($dir | path exists) { error make {msg: $"no directory ($dir)"} }
    let dirs = contract-dirs $dir
    if $name == null { return (glob ($dirs | first | path join '*.toml') | sort | each {|p| lint-file $p $dir } | flatten) }
    let p = contract-file $name $dirs
    if $p == null { return [{contract: $name, level: error, problem: $"does not load: no contract ($name) in ($dirs | str join ', ')"}] }
    lint-file $p $dir
}

def lint-file [p: string, dir?: string] {
    let stem = $p | path parse | get stem
    let raw = try { {c: (open $p)} } catch {|e| {error: $e.msg} }
    if $raw.error? != null { return [{contract: $stem, level: error, problem: $"does not load: ($raw.error)"}] }
    let own = $raw.c
    let meta = $own.metadata? | default {}
    let loaded = try { {c: (ai-contract-load $p --dir $dir)} } catch {|e| {error: $e.msg} }
    let named = [name version description] | where {|k| $meta | get -o $k | is-empty } | each {|k| $"no metadata.($k)" }
    let misnamed = if ($meta.name? | is-not-empty) and ($meta.name | str replace -a '-' '_') != $stem { [$"name ($meta.name) does not match the file ($stem).toml"] } else { [] }
    let failed = if $loaded.error? != null { [$"does not load: ($loaded.error)"] } else { [] }
    # one that does not load is judged on its own file, as far as that goes
    let c = $loaded.c? | default $own
    let fill = $c.schema?.fill? | default {} | transpose k spec
    let types = $fill | each {|f| try { field-schema ($meta.name? | default $stem) $f.k $f.spec; null } catch {|e| $e.msg } } | compact
    let verb = $c.action?.verb? | default ''
    let tools = $c.action?.tools? | default []
    # an abstract contract exists only to be extended: it is not asked, so it owes no shape of its own
    let abstract = $c.metadata?.abstract? | default false
    let unusable = if $loaded.error? != null or $abstract { [] } else {
        [(if $verb == 'Enrich' and ($fill | is-empty) { 'Enrich without schema.fill' })
         (if $verb in [Investigate Enact] and ($tools | is-empty) { $"($verb) without action.tools" })] | compact
    }
    let unknown = $tools | where {|t| $t not-in ($env.AI_TOOLS? | default {} | columns) } | each {|t| $"tool ($t) is not registered" }

    let prompt = if ($c.prompt? | is-empty) { '' } else { ai-contract-system $c }
    let own_prompt = if ($own.prompt? | is-empty) { '' } else { ai-contract-system $own }
    let unnamed = $fill | where {|f| $prompt !~ $"\\b($f.k | str replace -ra '(\W)' '\$1')\\b" } | each {|f| $"field ($f.k) is not named in the prompt" }
    # the answer is written in the declared order, so a verdict given first is not reasoned from the ground; whether that
    # costs anything differs by question (compare both)
    let is_ground = {|f| $f.k =~ '(^|_)(reason|ground|mechanism)' and ($f.spec.enum? == null) }
    let early = $fill | enumerate | where {|x| $x.item.spec.enum? != null } | each {|x|
        let after = $fill | skip ($x.index + 1) | where {|f| do $is_ground $f } | get -o k | default []
        if ($after | is-not-empty) { $"($x.item.k) is decided before ($after | str join ', '): compare it with the free text first" }
    } | compact
    let apart = if $loaded.error? == null and $verb == 'Enact' and not ($c.lineage | any {|l| $l starts-with 'worker v' }) { ['a developer contract that does not extend worker'] } else { [] }
    let tool_text = if $own_prompt =~ '(?im)^\s*(#+[^\n]*\btools\b[^\n]*|((your|the)\s+)?tools\s*(:[^\n]*)?)$' { ['the prompt has a Tools section: their schemas are sent already'] } else { [] }
    let size = $own_prompt | str length
    let long = if $size > 6000 { [$"own prompt is ($size) characters, over 6000"] } else { [] }

    let row = {|level| each {|x| {contract: ($meta.name? | default $stem), level: $level, problem: $x} } }
    [$failed $named $misnamed $types $unusable $unknown] | flatten | do $row error
        | append ([$unnamed $early $apart $tool_text $long] | flatten | do $row warn)
}

# Start a contract: <dir>/<name>.toml, minimal and valid, to be filled in; its path. Never over a file that is there.
export def ai-contract-new [
    name: string
    --extends: string@cmpl-contract
    --verb: string   # Enrich, Decide, Investigate or Enact; default: the parent's, else Enrich
    --dir: string
] {
    if $name !~ '^[A-Za-z0-9][A-Za-z0-9_-]*$' { error make {msg: $"a contract's name is letters, digits and '-': ($name)"} }
    let p = contract-dir $dir | path join $"($name | str replace -a '-' '_').toml"
    if ($p | path exists) { error make {msg: $"($p) is there already"} }
    let parent = if ($extends | is-empty) { null } else { ai-contract-load $extends --dir $dir }
    let verb = $verb | default ($parent.action?.verb? | default 'Enrich')
    if $verb not-in $VERBS { error make {msg: $"verb ($verb): ($VERBS | str join ', ') are the verbs"} }

    let tools = if $verb not-in [Investigate Enact] or ($parent.action?.tools? | is-not-empty) { [] } else {
        ['find_files' 'read_file'] | append (if $verb == 'Enact' { ['propose_edit' 'propose_write'] } else { [] })
    }
    let head = [
        '[metadata]' $'name = "($name)"' 'version = 1' 'description = "One line: what it does, and when to choose it."'
        ...(if $parent != null { [$'extends = "($parent.metadata.name)"'] } else { [] })
        '' '[role]' 'domain = ""' 'persona = ""'
        '' '[action]' $'verb = "($verb)"'
        ...(if ($tools | is-not-empty) { [$"tools = ($tools | to json -r)"] } else { [] })
    ]
    let body = match $verb {
        'Enrich' => [
            '' '[schema.input]' 'text = "what the record holds"'
            '' '[schema.fill.reason]' 'type = "string"'
            '' '[schema.fill.verdict]' 'enum = ["yes", "no", "cannot_tell"]'
            '' '[prompt]' "system = '''" 'Judge the text. reason: one sentence. verdict: yes, no, or cannot_tell.' "'''" 'lessons = []'
        ],
        'Decide' => [
            '' '[state]' 'fields = ["text"]'
            '' '[questions.holds]' 'type = "noul"' 'question = "Does it hold?"' 'yes = "It holds."' 'no = "It does not hold."' 'threshold = 0.9'
        ],
        _ => ['' '[prompt]' "system = '''" "What this contract's work needs and nothing else says." "'''" 'lessons = []']
    }
    mkdir ($p | path dirname)
    $head | append $body | append '' | str join "\n" | save --raw $p
    $p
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
    if ($c.metadata?.abstract? | default false) { error make {msg: $"contract ($name) is abstract: ask one that extends it"} }
    if $c.action.verb != 'Enrich' { error make {msg: $"contract ($name) is ($c.action.verb): ask it with ai-code, not ai-contract-ask"} }
    let fields = $c.schema?.fill? | default {} | columns
    let tag = if ($tag | is-empty) { $"contract ($c.metadata.name) v($c.metadata.version)" } else { $tag }
    let schema = ai-contract-schema $c
    let system = ai-contract-system $c
    let answers = $records
        | each {|r| {system: $system, user: ($r | to json -r), tag: $tag, schema: $schema} }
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
    if ($c.metadata?.abstract? | default false) { error make {msg: $"contract ($name) is abstract: ask one that extends it"} }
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

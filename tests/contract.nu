# Tests of the contracts (ai/contract.nu), no model called: nu tests/contract.nu
# Each works in a temporary directory of its own. What ran is printed; the first failure stops with its message.
use std/assert
use ../ai *

def fails [run: closure] { let m = (try { do $run | ignore; null } catch {|e| $e.msg }); assert ($m != null) 'expected an error'; $m }
def said [what: string, result: any] { print $"  ($what): ($result | to nuon)" }
def project [] { mktemp -d }
def put [dir: string, file: string] { save -f --raw ($dir | path join $"($file).toml") }

const WORKER = "
[metadata]
name = 'worker'
version = 1
description = 'works on a card'
[role]
domain = 'any'
persona = 'developer'
[action]
verb = 'Enact'
tools = ['find_files', 'read_file']
max_iterations = 20
[[standards]]
name = 'common'
[prompt]
system = '''
Read before you write.
'''
lessons = ['one patch, one result']
"
const CHILD = "
[metadata]
name = 'nu-dev'
version = 19
description = 'Nushell'
extends = 'worker'
[role]
domain = 'nushell'
[action]
tools = ['read_file', 'check_nu_syntax']
max_iterations = 30
[[standards]]
name = 'nushell'
[prompt]
system = '''
Write Nushell.
'''
lessons = ['a closure cannot capture a mut']
"
# An Enrich contract with these fill sections and prompt.
def enrich [name: string, fill: string, prompt: string] {
    $"[metadata]\nname = '($name)'\nversion = 1\ndescription = 'd'\n[action]\nverb = 'Enrich'\n[schema.input]\ntext = 't'\n($fill)\n[prompt]\nsystem = '($prompt)'\n"
}

def test1 [] {
    let d = (project)
    $WORKER | put $d worker
    $CHILD | put $d nu_dev
    let c = (ai-contract-load nu-dev --dir $d)
    said lineage $c.lineage
    assert equal $c.lineage ['worker v1' 'nu-dev v19']
    assert equal $c.path ($d | path join nu_dev.toml)
    assert equal $c.role {domain: nushell, persona: developer}
    assert equal $c.action {verb: Enact, tools: [find_files read_file check_nu_syntax], max_iterations: 30}
    assert equal $c.standards.name [common nushell]
    assert equal $c.prompt.lessons ['one patch, one result' 'a closure cannot capture a mut']
    assert equal $c.metadata {name: nu-dev, version: 19, description: Nushell, extends: worker}
    let text = "Read before you write.\n\nWrite Nushell.\n\nLessons:\n- one patch, one result\n- a closure cannot capture a mut"
    assert equal (ai-contract-system $c) $text
    assert equal (ai-contract-prompt $c).system $text
    # by path, the parent is found beside it without --dir
    assert equal (ai-contract-load ($d | path join nu_dev.toml)).lineage $c.lineage
    # the verb is the parent's
    assert equal (ai-contract-list --dir $d | where name == nu-dev | get verb) [Enact]
    # three deep, and a child with no prompt of its own
    "[metadata]\nname = 'third'\nversion = 2\ndescription = 'd'\nextends = 'nu-dev'\n" | put $d third
    let t = (ai-contract-load third --dir $d)
    assert equal $t.lineage ['worker v1' 'nu-dev v19' 'third v2']
    assert equal (ai-contract-system $t) $text
}

def test2 [] {
    let d = (project)
    enrich plain "[schema.fill.answer]\ntype = 'string'" 'give the answer' | put $d plain
    let c = (ai-contract-load plain --dir $d)
    assert equal ($c | reject path lineage) (open ($d | path join plain.toml))
    assert equal $c.lineage ['plain v1']
    assert equal (ai-contract-system $c) 'give the answer'
}

def test3 [] {
    let d = (project)
    let c = {|name, parent| $"[metadata]\nname = '($name)'\nversion = 1\ndescription = 'd'\nextends = '($parent)'\n[action]\nverb = 'Enact'\n[prompt]\nsystem = 's'\n" | put $d $name }
    do $c a b; do $c b c; do $c c a; do $c self self; do $c orphan2 orphan; do $c orphan nobody
    let circle = (fails { ai-contract-load a --dir $d })
    said circle $circle
    assert ($circle has 'a → b → c → a')
    assert ((fails { ai-contract-load self --dir $d }) has 'self → self')
    let missing = (fails { ai-contract-load orphan2 --dir $d })
    said missing $missing
    assert ($missing has 'orphan2 → orphan → nobody')
    # one broken contract does not hide the others
    assert ('orphan' in (ai-contract-list --dir $d | get name))
}

def test4 [] {
    let d = (project)
    enrich odd "[schema.fill.cites]\ntype = 'list of {from: string}'" 'cites' | put $d odd
    let c = (ai-contract-load odd --dir $d)
    let m = (fails { ai-contract-schema $c })
    said 'unknown type' $m
    assert (($m has 'odd') and ($m has 'cites') and ($m has 'list of'))
    assert ((fails { ai-contract-check $c {} {cites: 'x'} }) has 'cites')
    enrich nested "[schema.fill.rows]\ntype = 'array'\nitems = {n = {type = 'float'}}" 'rows' | put $d nested
    assert ((fails { ai-contract-schema (ai-contract-load nested --dir $d) }) has 'rows.items.n')
}

def test5 [] {
    let d = (project)
    enrich typed "[schema.fill]
s = {type = 'string'}
n = {type = 'number'}
i = {type = 'integer'}
b = {type = 'boolean'}
e = {enum = ['x', 'y']}
words = {type = 'array'}
kinds = {type = 'array', items = {enum = ['p', 'q']}}
rows = {type = 'array', max_items = 3, items = {kind = {enum = ['p', 'q']}, claim = {type = 'string'}}}" 's n i b e words kinds rows' | put $d typed
    let c = (ai-contract-load typed --dir $d)
    let s = (ai-contract-schema $c)
    assert equal $s.properties.kinds {type: array, items: {type: string, enum: [p q]}}
    assert equal ($s.properties.rows | select type maxItems) {type: array, maxItems: 3}
    assert equal $s.properties.rows.items.required [kind claim]
    let good = {s: a, n: 1.5, i: 2, b: false, e: x, words: [a b], kinds: [p], rows: [{kind: p, claim: z}]}
    let check = {|out| ai-contract-check $c {text: t} $out }
    assert equal (do $check $good) []
    assert equal (do $check ($good | merge {n: 1, words: [], rows: []})) []
    let bad = (do $check ($good | merge {s: 1, n: '1', i: 1.5, b: 'true', e: z, words: 'a, b', kinds: [p r], rows: [{kind: r, more: 1} text]}))
    said problems $bad
    assert equal $bad ['s: not a string' 'n: not a number' 'i: not an integer' 'b: not a boolean' "e: 'z' not one of x, y" 'words: not an array'
        "kinds[1]: 'r' not one of p, q" "rows[0].kind: 'r' not one of p, q" 'missing rows[0].claim' 'extra key rows[0].more' 'rows[1]: not a record']
    assert equal (do $check ($good | reject s | insert zz 1)) ['missing s' 'extra key zz']
}

def test6 [] {
    let d = (project)
    let lint = {|name, level| ai-contract-lint $name --dir $d | where level == $level | get -o problem | default [] }
    $WORKER | put $d worker
    $CHILD | put $d nu_dev
    assert equal (ai-contract-lint --dir $d) []
    'not = [toml' | put $d broken
    "[metadata]\nname = 'other'\n[action]\nverb = 'Enrich'\n[prompt]\nsystem = 's'\n" | put $d bare
    enrich typo "[schema.fill.x]\ntype = 'text'" 'x' | put $d typo
    "[metadata]\nname = 'undecided'\nversion = 1\ndescription = 'd'\n[action]\nverb = 'Decide'\n" | put $d undecided
    "[metadata]\nname = 'idle'\nversion = 1\ndescription = 'd'\n[action]\nverb = 'Investigate'\n[prompt]\nsystem = 's'\n" | put $d idle
    $CHILD | str replace check_nu_syntax no_such_tool | str replace "'nu-dev'" "'toolless'" | put $d toolless
    for n in [broken bare typo undecided idle toolless nowhere] { said $n (do $lint $n error) }
    assert ((do $lint broken error).0 has 'does not load')
    assert equal (do $lint bare error) ['no metadata.version' 'no metadata.description' 'name other does not match the file bare.toml' 'Enrich without schema.fill']
    assert ((do $lint typo error).0 has '"text"')
    assert ((do $lint undecided error).0 has 'questions')
    assert equal (do $lint idle error) ['Investigate without action.tools']
    assert equal (do $lint toolless error) ['tool no_such_tool is not registered']
    assert ((do $lint nowhere error).0 has 'no contract')

    enrich early "[schema.fill.verdict]\nenum = ['a', 'b']\n[schema.fill.reason]\ntype = 'string'" 'give a verdict' | put $d early
    enrich late "[schema.fill.reason]\ntype = 'string'\n[schema.fill.verdict]\nenum = ['a', 'b']" 'a reason, then a verdict' | put $d late
    ($WORKER | str replace "'worker'" "'alone'" | str replace 'Read before you write.' $"## Tools\nread_file reads.\n('' | fill -c x -w 6000)") | put $d alone
    for n in [early alone] { said $n (do $lint $n warn) }
    assert equal (do $lint early warn) ['field reason is not named in the prompt' 'verdict is decided before reason: compare it with the free text first']
    assert equal (ai-contract-lint late --dir $d) []
    assert equal (do $lint alone warn | length) 3
    assert equal (do $lint alone error) []
    # what is inherited is the parent's to answer for
    $CHILD | str replace "'nu-dev'" "'heir'" | str replace "'worker'" "'alone'" | put $d heir
    assert equal (do $lint heir warn) ['a developer contract that does not extend worker']
    assert equal (ai-contract-lint --dir $d | get contract | uniq | sort) [alone broken early heir idle other toolless typo undecided]
}

def test7 [] {
    let d = (project | path join contracts)
    for v in [Enrich Decide Investigate Enact] {
        let n = $"new-($v | str lowercase)"
        let p = (ai-contract-new $n --verb $v --dir $d)
        assert equal ($p | path basename) $"new_($v | str lowercase).toml"
        assert equal (ai-contract-load $n --dir $d).action.verb $v
        assert equal (ai-contract-lint $n --dir $d | where level == error) []
    }
    assert equal (open (ai-contract-new plain --dir $d)).action.verb Enrich
    $WORKER | put $d worker
    ai-contract-new my-dev --extends worker --dir $d | ignore
    assert equal (ai-contract-load my-dev --dir $d | get lineage) ['worker v1' 'my-dev v1']
    assert equal (ai-contract-load my-dev --dir $d | get action.verb) Enact
    assert equal (ai-contract-lint my-dev --dir $d) []
    let before = (open --raw ($d | path join my_dev.toml))
    said 'over a file' (fails { ai-contract-new my-dev --dir $d })
    assert equal (open --raw ($d | path join my_dev.toml)) $before
    said 'parent missing' (fails { ai-contract-new x --extends nobody --dir $d })
    said 'verb' (fails { ai-contract-new x --verb Consult --dir $d })
    said 'name' (fails { ai-contract-new ../x --dir $d })
    assert not ($d | path join x.toml | path exists)
}

# A contract that names a tool ai.nu does not have stops ai-code before a model is asked.
def test8 [] {
    let root = (mktemp -d --suffix .ai-code-contract-test)
    mkdir ($root | path join contracts)
    ['[metadata]' 'name = "broken"' 'version = 1' 'description = "x"' '[action]' 'verb = "Enact"' 'tools = ["read_file", "no_such_tool"]' '[prompt]' 'system = "x"']
        | str join "\n" | save ($root | path join contracts broken.toml)
    let said = (try { ai-code 'x' -d $root -c broken; '' } catch {|e| $e.msg })
    rm -r $root
    if $said !~ 'no tool no_such_tool' { error make {msg: $"a missing tool must stop the session: ($said)"} }
}

# An abstract contract is only to be extended: it owes no shape of its own, and it is never asked.
def test9 [] {
    let d = (project)
    let lint = {|name| ai-contract-lint $name --dir $d | where level == error | get -o problem | default [] }
    let write = {|name, meta, rest| $"[metadata]\nname = '($name)'\nversion = 1\ndescription = 'd'\n($meta)\n[role]\npersona = 'p'\n[action]\nverb = 'Enrich'\n($rest)\n[prompt]\nsystem = 'the answer'\n" | put $d $name }
    let fill = '[schema.fill.answer]'
    do $write abstract 'abstract = true' ''
    do $write bare '' ''
    do $write child "extends = 'abstract'" $fill
    do $write empty "extends = 'abstract'" ''
    for n in [abstract bare child empty] { said $n (do $lint $n) }
    assert equal (do $lint abstract) []
    assert equal (do $lint bare) ['Enrich without schema.fill']
    assert equal (do $lint child) []
    assert equal (do $lint empty) ['Enrich without schema.fill']
    # metadata is not inherited: a child of an abstract contract is judged as one written whole
    assert equal (ai-contract-load child --dir $d | get metadata.abstract? | default null) null
    # the list says which are abstract, from the contract's own metadata
    let listed = (ai-contract-list --dir $d | where name in [abstract child] | select name abstract | sort-by name)
    assert equal $listed [[name abstract]; [abstract true] [child false]]
    let refused = (fails { [{a: 1}] | ai-contract-ask abstract --dir $d })
    said 'ask' $refused
    assert ($refused has 'contract abstract is abstract: ask one that extends it')
    assert ((fails { [{a: 1}] | ai-contract-decide abstract --dir $d }) has 'is abstract: ask one that extends it')
}

def main [] {
    let tests = [
        [name run];
        ['1 extends' {|| test1 }]
        ['2 without extends or lessons' {|| test2 }]
        ['3 a circle, a missing parent' {|| test3 }]
        ['4 an unknown field type' {|| test4 }]
        ['5 the check knows the types' {|| test5 }]
        ['6 lint' {|| test6 }]
        ['7 new' {|| test7 }]
        ['8 a missing tool' {|| test8 }]
        ['9 an abstract contract' {|| test9 }]
    ]
    for t in $tests { print $t.name; do $t.run }
    print $"($tests | length) passed"
}

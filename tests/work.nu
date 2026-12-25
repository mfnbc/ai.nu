# Tests of the board's worker (ai/work.nu) without a model: nu tests/work.nu
# ai/ is copied to a temporary directory and its code.nu replaced by a stand-in ai-code that does what the card's title
# says; everything else is the real code, run in processes of its own. The dispatcher's question goes to a stand-in too,
# which answers what $env.ANSWER says; and the last tests run the real ai-code, only its call to the server replaced.
use std/assert
use ../ai/board.nu process-start

const AI = (path self ../ai)
const STAND_IN = r#'
# what the title asks for: `propose`, `short` (turns run out), `split`, `answer`, `boom`, `slow`, `plan`
export def ai-code [task: string, --dir(-d): path, --files(-f): list<string> = [], --purpose(-u): string, --contract(-c): string, --contracts: string,
    --max-turns: int, --analysis, --allow-run, --no-think, --try: string, --start-from: list<string> = [],
    --max-wait: duration, --no-turn, --quiet(-q)] {
    let log = (mktemp --tmpdir --suffix .nuon)
    let title = ($task | lines | first)
    if $title has boom { error make {msg: "no answer from http://10.9.8.7:80/v1"} }
    if $title has slow { sleep 60sec }
    if $title has plan {
        $env.AI_CODE_DIR = $dir
        let add = {|args| {tool: board_add, args: $args, result: (do ($env.AI_TOOLS | get board_add | get handler) $args {})} }
        let used = [(do $add {title: one, body: b, size: S, kind: code, contract: godot-developer}) (do $add {title: bad, body: b, size: XL, kind: code})
            (do $add {title: two, body: b, size: M, kind: code, after: [T002]})]
        {task: $task, contract: $contract, contracts: $contracts, tools: $used} | to nuon | save -f $log
        return {answer: planned, finished: true, proposals: [], turns: 3, tools: '', recurring_errors: [], log: $log}
    }
    let f = ($files | get -o 0 | default '' | str replace -r '\.proposed$' '')
    $env.AI_CODE_DIR = $dir
    let proposals = (if ($title has propose) and not $analysis {
        # what two sessions on one file would do to each other: seen by the test in overlap.txt
        let mark = ($dir | path join $"($f).busy")
        if ($mark | path exists) { $"($title)\n" | save --append ($dir | path join overlap.txt) }
        touch $mark; sleep 300ms; rm -f $mark
        $"export def f [] { '($title)' }\n" | save -f ($dir | path join $"($f).proposed"); [$f] } else { [] })
    let args = (if $title has split { {tool: board_split, args: {parts: [{title: a, body: b, size: S} {title: c, body: d, size: S}]}}
        } else if $title has propose { {tool: board_hand_in, args: {done: wrote, measured: '3 of 3', unfinished: nothing}} } else { null })
    let used = (if $args == null { [] } else { [($args | insert result (do ($env.AI_TOOLS | get $args.tool | get handler) $args.args {}))] })
    {task: $task, files: $files, start_from: $start_from, contract: $contract, contracts: $contracts, tools: $used} | to nuon | save -f $log
    {answer: (if $title has short { "(stopped after 3 turns; ...) half is done" } else { "the answer" }), finished: ($title not-has short),
     proposals: ($proposals | each {|p| {path: $p, proposed: $"($p).proposed", new: false} }), turns: 3, tools: '',
     recurring_errors: (if $title has short { [{error: 'readonly database', count: 4}] } else { [] }), log: $log}
}
'#

# in place of the server: what was asked is saved, and $env.ANSWER comes back
const ASK = r#'
export def ai-ask-batch [--purpose(-u): string, --url: string, --model: string, --temperature: float, --max-tokens: int = 0] {
    let asks = $in
    $asks | to nuon | save -f $env.ASKED
    $asks | each {|a| {content: $env.ANSWER, reason: '', error: '', model: fake} }
}
'#
const CALL = r#'
def ai-purpose-session [name: string] { {model: fake, adapter: openai, temperature: 0.0} }
def ai-call [session, --tag: string, --quiet, --thinking: int] { {content: 'the answer', tools: []} }
'#

# Contracts of a project, in <dir>.
def fixtures [dir: path] {
    mkdir $dir
    let write = {|name, verb, tools, more| $"[metadata]\nname = '($name)'\nversion = 3\ndescription = 'about ($name)'\n[action]\nverb = '($verb)'\ntools = ($tools | to json -r)\n[prompt]\nsystem = 'You are ($name).'\n($more)"
        | save ($dir | path join $"($name | str replace -a '-' '_').toml") }
    let board = [read_file board_list board_card board_split board_hand_in board_add]
    do $write godot-developer Enact $board ''
    do $write planner Investigate $board ''
    do $write dispatcher Enrich [] "[schema.fill.reason]\ntype = 'string'\n[schema.fill.card]\ntype = 'string'\n[schema.fill.contract]\ntype = 'string'\n"
}

def said [what: string, result: any] { print $"  ($what): ($result | to nuon)" }

def main [] {
    let tmp = (mktemp -d)
    cp -r $AI ($tmp | path join ai)
    let contract_nu = ($tmp | path join ai contract.nu)
    open --raw $contract_nu | str replace 'export def ai-ask-batch [' 'def ask-batch-of-the-server [' | $"($in)($ASK)" | save -f $contract_nu
    # the real ai-code, for the last tests
    cp -r ($tmp | path join ai) ($tmp | path join real)
    let code_nu = ($tmp | path join real code.nu)
    open --raw $code_nu | str replace 'use base.nu [ai-req ai-call]' 'use base.nu [ai-req]' | str replace 'use config.nu [ai-purpose-session]' $CALL | save -f $code_nu
    $STAND_IN | save -f ($tmp | path join ai code.nu)
    for d in [ai real] {
        let turn_nu = ($tmp | path join $d turn.nu)
        open --raw $turn_nu | str replace 'use config.nu [ai-purpose ai-purpose-session]' "def ai-purpose [] { [{name: ''}] }\ndef ai-purpose-session [name: string] { {name: $name} }" | save -f $turn_nu
    }
    $env.ASKED = ($tmp | path join asked.nuon)
    $env.ANSWER = ''
    # Set AI_TURNS to a directory of the test's own, so tests do not queue for the real servers.
    $env.AI_TURNS = ($tmp | path join turns)
    hide-env -i AI_CONTRACTS AI_BOARD_CARD AI_BOARD_PLAN AI_TURN
    let use_ai = $"use ($tmp)/ai *; "
    let run_in = {|ai: string, d: string, code: string| let r = (do { cd $d; ^nu -c $"use ($tmp)/($ai) *; ($code) | to nuon" } | complete)
        if $r.exit_code != 0 { error make {msg: $r.stderr} }; $r.stdout | from nuon }
    let run = {|d: string, code: string| do $run_in ai $d $code }
    let project = {|| let d = (mktemp -d); 'export def f [] { 1 }' | save ($d | path join a.nu); 'export def f [] { 1 }' | save ($d | path join b.nu); $d }
    let checks_left = {|| glob ($nu.cache-dir | path join ai-code run '*' 'check-*') | length }
    let before = (do $checks_left)

    print 'proposal, check that passes, one that fails, one that hangs'
    let d = (do $project)
    # real data behind a link in the sandbox copy: it must outlive the copy
    let data = (mktemp -d); 'kept' | save ($data | path join x.txt); ^ln -s $data ($d | path join data); 'data' | save ($d | path join .ai-code-link)
    do $run $d "ai-board-add 'propose A' b --files [a.nu] --check 'use a.nu *; if (f) !~ propose { exit 3 }; open data/x.txt'; ai-board-add 'propose B' b --files [b.nu] --check 'print why; exit 3'; ai-board-add 'answer C' b --size L --check 'sleep 60sec'"
    let r = (do $run $d "ai-work -n 9 --quiet --check-timeout 2sec")
    said rows ($r | select card outcome check proposals)
    assert equal ($r | select outcome check) [[outcome check]; [review pass] [review fail] [review fail]]
    let body = (do $run $d "ai-board-card T001").body
    assert ($body has 'PASS, 1 proposal(s) applied: kept') $body
    assert ($body has 'handed in: done: wrote | measured: 3 of 3 | unfinished: nothing')
    assert ((do $run $d "ai-board-card T003").body has 'stopped after 2sec')
    assert equal (open --raw ($d | path join a.nu)) 'export def f [] { 1 }'
    assert equal (open ($data | path join x.txt)) kept
    assert equal (do $checks_left) $before
    print ($body | lines | last 5 | str join "\n")

    print 'turns that ran out: back to ready with a round, blocked at the third; nothing goes to review'
    let d = (do $project)
    do $run $d "ai-board-add 'short propose' b --files [a.nu]"
    let r = (1..4 | each { do $run $d "ai-work -n 5 --quiet" } | flatten)
    said outcomes ($r | get outcome)
    assert equal ($r | get outcome) ['not finished: ready, rounds 1' 'not finished: ready, rounds 2' 'not finished: blocked, rounds 3']
    let c = (do $run $d "ai-board-card T001")
    assert equal ($c | select status proposals) {status: blocked, proposals: [a.nu]}
    assert ($c.body =~ '(?s)NOT finished.*4x readonly database')
    let second = (open $r.1.log)
    assert equal ($second | select files start_from) {files: [a.nu.proposed], start_from: [a.nu]}
    assert ($second.task has 'returned: ')

    print 'a card names its contract: it stands in for --contract'
    let d = (do $project)
    do $run $d "ai-board-add 'propose with contract' b --files [a.nu] --contract nu-plugin-developer; ai-board-add 'propose plain' b --files [b.nu]"
    let r = (do $run $d "ai-work -n 2 --quiet --contract rust-developer")
    assert equal ($r | get outcome) [review review]
    assert equal (open $r.0.log | get contract) 'nu-plugin-developer'
    assert equal (open $r.1.log | get contract) 'rust-developer'
    said 'contracts given' ($r | each {|row| open $row.log | get contract })

    print 'the dispatcher: the next card, and who takes one that names nobody'
    let d = (do $project)
    let theirs = ($d | path join contracts)
    fixtures $theirs
    do $run $d "ai-board-add 'answer A' 'brief A' --contract nu-plugin-developer; ai-board-add 'answer B' 'brief B'; ai-board-add 'answer C' b"
    let r = (with-env {ANSWER: '{"reason": "small", "card": "T002", "contract": "godot-developer"}'} { do $run $d "ai-work --quiet --choose" })
    assert equal $r.0.card T002
    assert equal (open $r.0.log | select contract contracts) {contract: godot-developer, contracts: $theirs}
    let asked = (open $env.ASKED | first)
    let input = ($asked.user | from json)
    said 'asked' $input.cards
    assert equal ($input.cards | first) {id: T001, title: 'answer A', size: M, kind: code, round: 1, summary: 'brief A'}
    assert ($input.developers has {name: godot-developer, description: 'about godot-developer'})
    assert equal ($asked.schema.properties | columns) [reason card contract]
    assert equal $asked.schema.properties.card.enum [T001 T002 T003]
    assert equal $asked.schema.properties.contract.enum $input.developers.name
    assert equal $asked.system 'You are dispatcher.'
    # a card's own contract stands, whatever the dispatcher says
    let r = (with-env {ANSWER: '{"reason": "x", "card": "T001", "contract": "godot-developer"}'} { do $run $d "ai-work --quiet --choose" })
    assert equal (open $r.0.log | get contract) nu-plugin-developer
    # the last card names nobody, so it is still asked for; no usable answer: the first card, under --contract
    rm $env.ASKED
    let r = (with-env {ANSWER: 'I would rather not'} { do $run $d "ai-work --quiet --choose --contract rust-developer" })
    assert equal ($r | select card) [[card]; [T003]]
    assert equal (open $r.0.log | get contract) rust-developer
    assert ($env.ASKED | path exists)
    assert ((do $run $d "ai-board-card T003").body has 'no usable choice')
    rm $env.ASKED
    do $run $d "ai-board-add 'answer D' b; ai-board-add 'answer E' b"
    let r = (do $run $d $"ai-work --quiet --contracts '($d)/other'")
    assert equal $r.0.card T004
    assert equal (open $r.0.log | select contract contracts) {contract: nu-developer, contracts: $"($d)/other"}
    assert (not ($env.ASKED | path exists)) 'without --choose no model is asked'

    print 'the planner: a goal, and its cards proposed on the board'
    let e = (do $project)
    fixtures ($e | path join contracts)
    do $run $e "ai-board-add 'here already' b"
    let r = (do $run $e "ai-plan 'plan the parser'")
    said cards ($r.cards | select id title status after contract)
    assert equal ($r.cards | select id status after contract) [[id status after contract]; [T002 proposed [] godot-developer] [T003 proposed [T002] '']]
    let log = (open $r.log)
    assert equal $log.contract planner
    assert ($log.task has 'godot-developer: about godot-developer')
    assert ($log.tools.1.result starts-with 'Not added')

    print 'the real ai-code: whose contract, its lineage, which of the board tools'
    let session = {|before: string, code: string| let r = (do $run_in real $e $"($before)($code)"); let l = (open $r.log); rm -f $r.log
        {contract: $l.contract, lineage: $l.lineage, system: $l.req.messages.0.content, tools: ($l.req.tools.function.name? | default [])} }
    # the log keeps the tools offered in the last turn
    let s = (do $session '' "ai-code 'x' --contract godot-developer --quiet")
    said 'no board' $s
    assert equal ($s | select contract lineage tools) {contract: 'godot-developer v3', lineage: ['godot-developer v3'], tools: [read_file]}
    assert ($s.system starts-with 'You are godot-developer.')
    assert equal (do $session "$env.AI_BOARD_CARD = 'T001'; " "ai-code 'x' --contract godot-developer --quiet").tools [read_file board_list board_card board_split board_hand_in]
    assert equal (do $session "$env.AI_BOARD_PLAN = 'nu-developer'; " "ai-code 'x' --contract planner --quiet").tools [read_file board_list board_card board_add]
    # the other places a contract is looked for: $env.AI_CONTRACTS, then --contracts; and ai.nu's own after them
    let far = ($e | path join far)
    mv ($e | path join contracts) $far
    assert equal (do $session $"$env.AI_CONTRACTS = '($far)'; " "ai-code 'x' --contract godot-developer --quiet").contract 'godot-developer v3'
    assert equal (do $session '' $"ai-code 'x' --contract godot-developer --contracts '($far)' --quiet").contract 'godot-developer v3'
    let missing = (do $run_in real $e "try { ai-code 'x' --contract godot-developer --quiet; '' } catch {|e| $e.msg }")
    assert ($missing has 'no contract godot-developer') $missing

    # ai.nu's own: the standards with no sections are only searched, and a planner has no way to split or hand in
    let s = (do $session '' "ai-code 'x' --contract nu-developer --quiet")
    said lineage $s.lineage
    assert equal ($s.lineage | length) 2
    assert ($s.system has 'Lessons:' and $s.system not-has '# Standard:')
    let s = (do $session "$env.AI_BOARD_PLAN = 'nu-developer'; " "ai-code 'x' --contract planner --allow-run --quiet")
    assert equal ($s.tools | sort) [board_add board_card board_list find_files project_checks read_file run_nu]

    print 'ai-task: the dispatcher routes a task to a contract, or to none'
    let pick = {|answer| with-env {ANSWER: $answer} { do $run_in real $e $"try { ai-task 'move the player' --dir '($far)' --pick } catch {|e| $e.msg }" } }
    let r = (do $pick '{"reason": "GDScript", "card": "task", "contract": "godot-developer"}')
    assert equal $r {name: godot-developer, verb: Enact, from: $far, reason: GDScript}
    let names = (open $env.ASKED | first | get schema.properties.contract.enum)
    said 'may be named' $names
    assert ('none' in $names and 'planner' not-in $names)
    said none (do $pick '{"reason": "it is a poem", "card": "task", "contract": "none"}')
    assert ((do $pick '{"reason": "it is a poem", "card": "task", "contract": "none"}') has 'no contract fits (it is a poem)')
    assert ((do $pick 'hm') has 'no contract fits')
    # an abstract contract is only extended, never asked: ai-task leaves it out of eligible, named or chosen
    "[metadata]\nname = 'abstract'\nversion = 1\ndescription = 'only extended'\nabstract = true\n[action]\nverb = 'Enact'\ntools = ['read_file']\n[prompt]\nsystem = 'x'\n" | save ($far | path join abstract.toml)
    let named = (do $run_in real $e "try { ai-task 'move the player' --dir '($far)' --contract abstract --pick } catch {|e| $e.msg }")
    said 'named abstract' $named
    assert ($named has 'cannot take')

    print 'split, analysis, a broken server'
    let d = (do $project)
    do $run $d "ai-board-add 'split this' b; ai-board-add 'propose nothing' b --kind analysis --files [a.nu] --size L"
    let r = (do $run $d "ai-work -n 5 --quiet")
    said rows ($r | select card outcome)
    assert equal ($r | get outcome) [split review]
    assert ((do $run $d "ai-board-card T002").body has 'handed in: the answer')
    do $run $d "ai-board-add 'boom' b --size S; ai-board-add 'answer' b --size S"
    let r = (do $run $d "ai-work -n 5 --quiet")
    assert equal ($r | get outcome) ['session failed: stopped']
    let c = (do $run $d "ai-board-card T005")
    said 'last line' ($c.body | lines | last)
    assert equal ($c | select status rounds) {status: ready, rounds: 0}
    assert ($c.body !~ '10\.9')

    print 'a worker that is killed'
    let d = (do $project)
    do $run $d "ai-board-add 'slow' b"
    let job = (job spawn { ^nu -c $"($use_ai)ai-work -d '($d)' --quiet" | complete | ignore })
    mut tries = 0
    while (do $run $d "ai-board").0.status != doing and $tries < 40 { sleep 250ms; $tries += 1 }
    let held = (do $run $d "ai-board-release")
    assert equal $held.0.released false
    ^kill -9 $held.0.pid
    sleep 500ms
    let r = (do $run $d "ai-board-release")
    said released ($r | select id released why)
    assert equal $r.0.released true
    assert equal (do $run $d "ai-board").0.status ready

    print 'four workers on one board, twelve cards, six files'
    let d = (do $project)
    do $run $d "1..12 | each {|i| ai-board-add $'propose ($i)' b --files [$'f($i mod 6).nu'] }"
    let r = (1..4 | par-each --threads 4 {|w| do $run $d $"ai-work -n 12 --quiet --purpose w($w)" } | flatten)
    let cards = (do $run $d "ai-board --full")
    let takes = ($cards | get body | each {|b| $b | lines | where {|l| $l =~ ': taken$' } | length })
    said 'cards worked on' ($r | get card | sort)
    said 'times each was taken' $takes
    # the second card on a file waits until the first is reviewed, so six are done and six are left
    assert equal ($r | get card | uniq | length) ($r | length)
    assert equal ($cards | where status == review | get files | flatten | sort) [f0.nu f1.nu f2.nu f3.nu f4.nu f5.nu]
    assert equal ($cards | where status == ready | length) 6
    assert (not ($d | path join overlap.txt | path exists)) 'two sessions wrote one file at once'

    print 'turns: another project holds the server'
    let d = (do $project)
    # this very process holds it, so the holder is alive
    let holder = ($env.AI_TURNS | path join reasoner holder)
    mkdir $holder
    rm -f ...(glob ($holder | path join '*.nuon'))
    {by: other, pid: $nu.pid, start: (process-start $nu.pid), time: now} | to nuon | save ($holder | path join busy.nuon)
    assert equal (do $run $d "ai-work --quiet") []
    do $run $d "ai-board-add 'propose A' b --files [a.nu]; ai-board-add 'propose B' b --files [b.nu]"
    let gave_up = (do $run $d "try { ai-work --quiet --max-wait 1sec; '' } catch {|e| $e.msg }")
    said 'gave up' $gave_up
    assert ($gave_up has 'no turn on reasoner after 1sec: other holds it')
    assert equal (do $run $d "ai-board --full" | select status rounds) [[status rounds]; [ready 0] [ready 0]]
    assert equal (do $run $d "ai-work --quiet --no-turn" | select card outcome waited) [[card outcome waited]; [T001 review 0sec]]

    print 'turns: free again; the check runs when the turn is passed on, and nobody queues after the last card'
    rm ($holder | path join busy.nuon)
    let seen = ($tmp | path join seen.txt)
    let d = (do $project)
    with-env {CHECK: $"use ($tmp)/ai *; $'\(ai-turns | get 0.holder)@\($env.AI_TURN? | default none)' | save -f '($seen)'"} {
        do $run $d "ai-board-add 'propose C' b --files [a.nu] --check $env.CHECK" }
    let r = (do $run $d "ai-work --quiet -n 5")
    assert equal ($r | select outcome check) [[outcome check]; [review pass]]
    said 'holder and marker in the check' (open --raw $seen)
    assert equal (open --raw $seen) '@none'

    print passed
}

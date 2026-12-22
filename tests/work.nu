# Tests of the board's worker (ai/work.nu) without a model: nu tests/work.nu
# ai/ is copied to a temporary directory and its code.nu replaced by a stand-in ai-code that does what the card's title
# says; everything else is the real code, run in processes of its own.
use std/assert

const AI = (path self ../ai)
const STAND_IN = r#'
# what the title asks for: `propose`, `short` (turns run out), `split`, `answer`, `boom`, `slow`
export def ai-code [task: string, --dir(-d): path, --files(-f): list<string> = [], --purpose(-u): string, --contract(-c): string,
    --max-turns: int, --analysis, --allow-run, --no-think, --try: string, --start-from: list<string> = [], --quiet(-q)] {
    let log = (mktemp --tmpdir --suffix .nuon)
    let title = ($task | lines | first)
    if $title has boom { error make {msg: "no answer from http://10.9.8.7:80/v1"} }
    if $title has slow { sleep 60sec }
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
    {task: $task, files: $files, start_from: $start_from, contract: $contract, tools: $used} | to nuon | save -f $log
    {answer: (if $title has short { "(stopped after 3 turns; ...) half is done" } else { "the answer" }), finished: ($title not-has short),
     proposals: ($proposals | each {|p| {path: $p, proposed: $"($p).proposed", new: false} }), turns: 3, tools: '',
     recurring_errors: (if $title has short { [{error: 'readonly database', count: 4}] } else { [] }), log: $log}
}
'#

def said [what: string, result: any] { print $"  ($what): ($result | to nuon)" }

def main [] {
    let tmp = (mktemp -d)
    cp -r $AI ($tmp | path join ai)
    $STAND_IN | save -f ($tmp | path join ai code.nu)
    let use_ai = $"use ($tmp)/ai *; "
    let run = {|d: string, code: string| let r = (do { cd $d; ^nu -c $"($use_ai)($code) | to nuon" } | complete)
        if $r.exit_code != 0 { error make {msg: $r.stderr} }; $r.stdout | from nuon }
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
    print passed
}

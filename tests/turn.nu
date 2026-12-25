# Tests of the token ring (ai/turn.nu), no model called: nu tests/turn.nu
# Each works in a temporary directory of its own. What ran is printed; the first failure stops with its message.
use std/assert
use ../ai *
use ../ai/board.nu process-start

const TURN = (path self ../ai/turn.nu)
def said [what: string, result: any] { print $"  ($what): ($result | to nuon)" }
def project [] { let d = (mktemp -d); cd $d; $d }

# A waiter row as ai-turn writes it: project, pid, start, time.
def w [project: string, pid: int] {
    {project: $project, pid: $pid, start: (process-start $pid), time: (date now | format date '%Y-%m-%d %H:%M:%S')}
}

def test1 [] {
    # next-turn is a pure function: the first project name after `last`, round to the first; of that project the oldest
    let a = (w ant $nu.pid)
    let b = (w bee $nu.pid)
    let c = (w cat $nu.pid)
    let ws = [$a $b $c]
    assert equal (next-turn $ws ant | get project) bee
    assert equal (next-turn $ws bee | get project) cat
    assert equal (next-turn $ws cat | get project) ant
    # a project that is not waiting is skipped; an unknown `last` starts at the first
    assert equal (next-turn $ws zoo | get project) ant
    assert equal (next-turn [] '') null
    # a dead waiter is passed over
    let dead = {project: dog, pid: 999999, start: 'gone', time: 'd'}
    assert equal (next-turn ($ws | append $dead) ant | get project) bee
    said 'next-turn' (next-turn $ws ant | get project)
    # of one project's several jobs the oldest file comes first: the waiters are in the order they came
    let a2 = ($a | update time 'later')
    assert equal (next-turn [$a $a2 $b] bee | get time) $a.time
    said 'oldest job of the project' (next-turn [$a $a2 $b] bee | get time)
}

def test2 [] {
    # one holder at a time: three projects, one server, each job appends its name
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    let log = ($d | path join log)
    "" | save $log
    let job = {|name| $"ai-turn one --project ($name) {|| '($name) ' | save --append '($log)' }" }
    # run them one after another: the ring hands the turn on, so each sees the last
    for n in [ant bee cat] { let s = (do $job $n); ^nu -n -c $"use ($TURN) *; $env.AI_TURNS = '($d | path join turns)'; ($s)" | ignore }
    assert equal (open --raw $log | str trim) 'ant bee cat'
    said 'one after another' (open --raw $log | str trim)
    # the last turn is written, the holder and the wait are free
    assert equal (open --raw ($d | path join turns | path join one | path join last)) 'cat'
    assert equal (ai-turns | get 0.holder) ''
    said 'ai-turns' (ai-turns)
}

def test3 [] {
    # a turn within a turn on the same server runs at once and returns the job's value
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    let v = (ai-turn one {|| ai-turn one {|| 42 } } --project ant)
    assert equal $v 42
    said 'nested turn' $v
    # an error in the job frees the turn and reaches the caller with its message
    let m = (try { ai-turn one {|| error make {msg: 'inner fault'} } --project ant } catch {|e| $e.msg })
    assert equal $m 'inner fault'
    said 'error reaches the caller' $m
    # the turn is free again: another job runs
    let log = ($d | path join log)
    "" | save $log
    ai-turn one {|| 'after ' | save --append $log } --project ant | ignore
    assert equal (open --raw $log | str trim) 'after'
    said 'turn free after the fault' (open --raw $log | str trim)
}

def test4 [] {
    # a dead holder is passed over: a waiter takes the turn when its holder's process is gone
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    let log = ($d | path join log)
    "" | save $log
    # a holder whose process is gone: start time that does not match
    mkdir ($d | path join turns | path join one | path join holder)
    {by: gone, pid: 999999, start: 'gone', time: 'x'} | to nuon | save --raw ($d | path join turns | path join one | path join holder | path join g.nuon)
    # a waiter that finds the dead holder takes the turn
    let r = (^nu -n -c $"use ($TURN) *; $env.AI_TURNS = '($d | path join turns)'; ai-turn one {|| 'took ' | save --append '($log)' } --project ant" | complete)
    assert equal $r.exit_code 0
    assert equal (open --raw $log | str trim) 'took'
    said 'dead holder passed over' (open --raw $log | str trim)
    # the dead holder's file is gone, the new one is written and freed
    assert equal (ls ($d | path join turns | path join one | path join holder) | length) 0
    said 'holder free after' (ls ($d | path join turns | path join one | path join holder) | length)
}

def test5 [] {
    # six projects at once, three turns each; two are killed while they hold the turn. `in` is a directory only one can
    # make, so a second holder shows as OVERLAP.
    let d = (project)
    "" | save ($d | path join log)
    let job = r##'$env.AI_TURNS = 'DIR/turns'; use MODULE *
        for i in 1..3 { ai-turn one --project 'NAME' {||
            if (^mkdir DIR/in | complete).exit_code != 0 { "OVERLAP\n" | save --append DIR/log }
            "NAME\n" | save --append DIR/log
            sleep 50ms
            ^rmdir DIR/in
            if 'NAME' in [b e] and $i == 2 { ^kill -9 $nu.pid }
        } }'##
    [a b c d e f] | par-each --threads 6 {|p|
        ^nu -n -c ($job | str replace -a DIR $d | str replace -a MODULE $TURN | str replace -a NAME $p) | complete
    } | ignore
    let turns = (open --raw ($d | path join log) | lines)
    assert ('OVERLAP' not-in $turns)
    assert equal ($turns | uniq --count | sort-by value | each {|r| $"($r.value)($r.count)" }) [a3 b2 c3 d3 e2 f3]
    assert equal (ls ($d | path join turns one wait) | length) 0
    said 'six at once, two killed' ($turns | str join ' ')
}

def main [] {
    let tests = [
        [name run];
        ['1 next-turn is a pure function' {|| test1 }]
        ['2 one holder at a time' {|| test2 }]
        ['3 nested turn and a fault' {|| test3 }]
        ['4 a dead holder is passed over' {|| test4 }]
        ['5 six at once, two killed while they hold it' {|| test5 }]
    ]
    for t in $tests { print $t.name; do $t.run }
    print $"($tests | length) passed"
}
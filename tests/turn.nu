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

def test6 [] {
    # criterion 2: when the turn comes, choose again; if the answer is another server, leave this one and join the other
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    let head = $"use ($TURN) *; $env.AI_TURNS = '($d | path join turns)'; "
    let bg = {|name, code|
        ($head + $code) | save -f ($d | path join $"($name).nu")
        ^sh -c $"nu -n ($d)/($name).nu > ($d)/($name).out 2>&1 & echo $!" | str trim | into int
    }
    # zoo holds `one` for four seconds
    do $bg hold "ai-turn one {|| sleep 4sec } --project zoo" | ignore
    let t = (date now)
    while (ai-turns | where server == one | get -o 0.holder | default '') != 'zoo' {
        if ((date now) - $t) > 15sec { error make {msg: 'zoo never held one'} }
        sleep 100ms
    }
    # the mover waits on `one` but its --choose now answers `two`, so when the turn comes it leaves `one`
    'one' | save -f ($d | path join pick)
    do $bg mover $"print \(ai-turn reasoner {|| $env.AI_TURN | from nuon | get server} --project a --choose {|| open --raw '($d)/pick' | str trim }\)" | ignore
    let t2 = (date now)
    while (ls ($d | path join turns one wait) | length) == 0 {
        if ((date now) - $t2) > 15sec { error make {msg: 'mover never waited'} }
        sleep 100ms
    }
    'two' | save -f ($d | path join pick)
    let t3 = (date now)
    while not ((try { open --raw ($d | path join mover.out) } catch { '' }) =~ '(?m)^(one|two)$') {
        if ((date now) - $t3) > 15sec { error make {msg: 'mover never ran'} }
        sleep 100ms
    }
    let g = ((open --raw ($d | path join mover.out) | lines) | last)
    assert equal $g 'two'
    said 'the other server is joined' $g
    # the turn is passed on: neither server is held and no wait files are left
    assert equal (ai-turns | where server == one | get -o 0.holder | default '') ''
    assert equal (ai-turns | where server == two | get -o 0.holder | default '') ''
    assert equal (ls ($d | path join turns one wait) | length) 0
    said 'turn passed on' (ai-turns)
}

def test7 [] {
    # criterion 3: --project wins; else the nearest .ai-project file at --dir or above; else the directory's name
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    mkdir ($d | path join proj sub deep)
    "mail" | save ($d | path join proj .ai-project)
    # --project wins over the file
    let p1 = (ai-turn one {|| ai-turns | get 0.holder } --project explicit --dir ($d | path join proj sub deep))
    assert equal $p1 'explicit'
    said '--project wins' $p1
    # the nearest .ai-project file below --dir
    let p2 = (ai-turn one {|| ai-turns | get 0.holder } --dir ($d | path join proj sub deep))
    assert equal $p2 'mail'
    said 'nearest .ai-project' $p2
    # else the directory's own name
    let p3 = (ai-turn one {|| ai-turns | get 0.holder } --dir $d)
    assert equal $p3 ($d | path basename)
    said 'directory name' $p3
}

def test8 [] {
    # criterion 5: AI_TURN is believed only when its server's holder has the same pid and start and is alive;
    # a turn on another server is refused at once; an unbelieved marker is ignored
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    # a turn within a turn on the same server runs at once
    let v = (ai-turn one {|| ai-turn one {|| 42 } } --project ant)
    assert equal $v 42
    said 'nested same server' $v
    # and so does a program that a program of the job starts: child and grandchild ask for the turn again
    let inner = $"use ($TURN) *; print \(ai-turn one {|| 43 } --project c --max-wait 2sec)"
    let outer = $"use ($TURN) *; ai-turn one {|| ^nu -n -c ($inner | to nuon) } --project b --max-wait 2sec"
    let g = (ai-turn one {|| ^nu -n -c $outer | complete } --project ant)
    assert equal ($g.stdout | str trim) '43'
    said 'child and grandchild' ($g.stdout | str trim)
    # a server that cannot be chosen when the turn comes leaves no place in the line behind
    let e = (try { ai-turn one {|| 1 } --project a --choose {|| let f = ($d | path join asked); if ($f | path exists) { error make {msg: 'no server'} }; '' | save $f; 'one' } } catch {|e| $e.msg })
    assert equal $e 'no server'
    assert equal (ls ($d | path join turns one wait) | length) 0
    said 'failed choice leaves the line' $e
    # a turn on another server is an error at once
    let m = (try { ai-turn one {|| ai-turn two {|| 1 } --project a } --project a } catch {|e| $e.msg })
    assert ($m | str contains 'holds one')
    assert ($m | str contains 'two')
    said 'second server refused' $m
    # an unbelieved marker is ignored: with a live holder the job waits, and --max-wait ends it
    let head = $"use ($TURN) *; $env.AI_TURNS = '($d | path join turns)'; "
    ($head + "ai-turn one {|| sleep 6sec } --project zoo") | save -f ($d | path join hold.nu)
    ^sh -c $"nu -n ($d)/hold.nu > ($d)/hold.out 2>&1 & echo $!" | ignore
    let t = (date now)
    while (ai-turns | where server == one | get -o 0.holder | default '') != 'zoo' {
        if ((date now) - $t) > 15sec { error make {msg: 'zoo never held one'} }
        sleep 100ms
    }
    let m2 = (try {
        $env.AI_TURN = ({server: one, pid: 999999, start: 'gone', waited: 0sec} | to nuon)
        ai-turn one {|| 7 } --project a --max-wait 1sec
    } catch {|e| $e.msg })
    assert ($m2 | str contains 'no turn on one after 1sec')
    said 'unbelieved marker ignored' $m2
    hide-env AI_TURN
}

def test9 [] {
    # criterion 6: --max-wait removes the wait file and fails naming the server, the wait and the holder
    let d = (project)
    $env.AI_TURNS = ($d | path join turns)
    let head = $"use ($TURN) *; $env.AI_TURNS = '($d | path join turns)'; "
    ($head + "ai-turn one {|| sleep 6sec } --project zoo") | save -f ($d | path join hold.nu)
    ^sh -c $"nu -n ($d)/hold.nu > ($d)/hold.out 2>&1 & echo $!" | ignore
    let t = (date now)
    while (ai-turns | where server == one | get -o 0.holder | default '') != 'zoo' {
        if ((date now) - $t) > 15sec { error make {msg: 'zoo never held one'} }
        sleep 100ms
    }
    let m = (try { ai-turn one {|| 1 } --project a --max-wait 1sec } catch {|e| $e.msg })
    assert ($m | str contains 'no turn on one after 1sec')
    assert ($m | str contains 'zoo')
    said 'max-wait message' $m
    # the job that gave up left the line: no wait files remain
    assert equal (ls ($d | path join turns one wait) | length) 0
    said 'wait file removed' (ls ($d | path join turns one wait) | length)
}

def main [] {
    let tests = [
        [name run];
        ['1 next-turn is a pure function' {|| test1 }]
        ['2 one holder at a time' {|| test2 }]
        ['3 nested turn and a fault' {|| test3 }]
        ['4 a dead holder is passed over' {|| test4 }]
        ['5 six at once, two killed while they hold it' {|| test5 }]
        ['6 re-choose server on turn' {|| test6 }]
        ['7 project resolution' {|| test7 }]
        ['8 AI_TURN marker and second server refused' {|| test8 }]
        ['9 --max-wait removes wait file and fails' {|| test9 }]
    ]
    for t in $tests { print $t.name; do $t.run }
    print $"($tests | length) passed"
}
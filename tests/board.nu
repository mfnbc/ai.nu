# Tests of the task board (ai/board.nu, and the model's tools for it), no model called: nu tests/board.nu
# Each works in a temporary directory of its own. What ran is printed; the first failure stops with its message.
use std/assert
use ../ai *

const BOARD = (path self ../ai/board.nu)
def fails [run: closure] { let m = (try { do $run | ignore; null } catch {|e| $e.msg }); assert ($m != null) 'expected an error'; $m }
def said [what: string, result: any] { print $"  ($what): ($result | to nuon)" }
def project [] { let d = (mktemp -d); cd $d; $d }

def test1 [] {
    let d = (project)
    ai-board-add 'first' 'body one' --dir $d --size L | ignore
    ai-board-add 'second' 'body two' --dir $d --size S | ignore
    ai-board-add 'third' 'body three' --dir $d --size S --after [T001 T002] | ignore
    let next = (ai-board-next --dir $d | get id)
    assert equal $next [T002 T001]
    said next $next
    said 'take T003' (fails { ai-board-take T003 --dir $d })
    said 'add after T009' (fails { ai-board-add x y --after [T009] --dir $d })
}

def test2 [] {
    let d = (project)
    ai-board-add 'one' 'body' --dir $d | ignore
    assert equal (ai-board-take T001 --by a --dir $d | select status by) {status: doing, by: a}
    said 'take again' (fails { ai-board-take T001 --by b --dir $d })
    said 'accept while doing' (fails { ai-board-accept T001 --dir $d })
    assert equal (ai-board-hand-in T001 "did it\nmeasured 3" --dir $d).status review
    assert equal (ai-board-accept T001 --dir $d).status done
    said 'return when done' (fails { ai-board-return T001 no --dir $d })
    print ((ai-board-card T001 --dir $d).body | lines | each {|l| $'    ($l)' } | str join "\n")
}

def test3 [] {
    let d = (project)
    ai-board-add 'one' 'b' --dir $d | ignore
    ai-board-add 'two' 'b' --dir $d --files [x.nu] --kind docs --contract rust-developer | ignore
    let c = (ai-board-split T002 [[title body size]; [p1 b1 S] [p2 b2 M]] --dir $d)
    assert equal ($c | select status after) {status: blocked, after: [T003 T004]}
    assert equal (ai-board-card T003 --dir $d | select status parent files kind contract) {status: proposed, parent: T002, files: [x.nu], kind: docs, contract: rust-developer}
    assert equal (ai-board-next --dir $d | get id) [T001]
    for id in [T003 T004] {
        ai-board-accept $id --dir $d | ignore; ai-board-take $id --dir $d | ignore
        assert ('T002' not-in (ai-board-next --dir $d | get -o id | default []))
        ai-board-hand-in $id ok --dir $d | ignore; ai-board-accept $id --dir $d | ignore
    }
    let next = (ai-board-next --dir $d | get id)
    assert equal $next [T001 T002]
    said next $next
    assert equal (ai-board-take T002 --dir $d).status doing
    # a split that is refused: one part deleted, one left as proposed, the card reopened without them
    let e = (project)
    ai-board-add 'one' 'b' --dir $e | ignore
    ai-board-split T001 [[title body]; [p1 b1] [p2 b2]] --dir $e | ignore
    rm ($e | path join board T002.md)
    let c = (ai-board-return T001 'do it whole' --dir $e)
    assert equal ($c | select status after) {status: ready, after: []}
    assert equal (ai-board-next --dir $e | get id) [T001]
    print (ai-board-show --dir $d | lines | each {|l| $'    ($l)' } | str join "\n")
}

def test4 [] {
    let d = (project)
    ai-board-add 'one' 'b' --dir $d | ignore
    let back = {|why| ai-board-take T001 --dir $d | ignore; ai-board-hand-in T001 n --dir $d | ignore; ai-board-return T001 $why --dir $d }
    let c = (do $back 'the filter drops empty rows')
    assert equal ($c | select status rounds) {status: ready, rounds: 1}
    assert ($c.body has 'returned: the filter drops empty rows')
    said 'last line' ($c.body | lines | last)
    do $back two | ignore
    let c = (do $back three)
    assert equal ($c | select status rounds) {status: blocked, rounds: 3}
    assert equal (ai-board-next --dir $d) []
    said 'take when blocked' (fails { ai-board-take T001 --dir $d })
    assert equal (ai-board-return T001 'brief rewritten' --dir $d | select status rounds) {status: ready, rounds: 0}
}

def test5 [] {
    let d = (project)
    let body = "intro\n---\nid: not front matter\n---\n\n  é \"q\" $x `c` # h\n## Log of something\n"
    ai-board-add 'odd: # "title"' $body --dir $d --check 'nu -c "1 == 1"' | ignore
    let a = (ai-board-card T001 --dir $d)
    assert ($a.body starts-with $body)
    assert equal ($a | select title check) {title: 'odd: # "title"', check: 'nu -c "1 == 1"'}
    let b = (ai-board-log T001 noted --dir $d)
    assert ($b.body starts-with $a.body)
    assert equal (ai-board-card T001 --dir $d) $b
    said body ($b.body | str substring 0..60)
    let c = (ai-board-log T001 $"failed at http://10.1.2.3:80/v1 and 10.1.2.3 with (['sk' 'abc-1'] | str join '-')" --dir $d)
    assert ($c.body !~ '10\.1|sk-')
    said scrubbed ($c.body | lines | last)
}

def test6 [] {
    let d = (project)
    for i in 1..6 { ai-board-add $"card ($i)" b --dir $d | ignore }
    # 12 processes each try every card, as fast as they can, and keep what they get
    let got = (1..12 | par-each --threads 12 {|w|
        ^nu -n -c $"use ($BOARD) *; [T001 T002 T003 T004 T005 T006] | shuffle | each {|i| try { ai-board-take $i --by w($w) --dir '($d)' | get id } catch { null } } | compact | to nuon" | from nuon } | flatten)
    assert equal ($got | sort) [T001 T002 T003 T004 T005 T006]
    said 'taken, by 12 processes' ($got | sort)
    # and 12 that add at once lose no card
    1..12 | par-each --threads 12 {|w| ^nu -n -c $"use ($BOARD) *; ai-board-add 'new ($w)' b --dir '($d)' | ignore" } | ignore
    assert equal (ai-board --dir $d | length) 18
    assert equal (ai-board --dir $d | get title | uniq | length) 18
    said 'cards after 12 adds at once' (ai-board --dir $d | length)
}

def test7 [] {
    let d = (project)
    for i in 1..4 { ai-board-add $"card ($i)" b --dir $d | ignore }
    ^nu -n -c $"use ($BOARD) *; ai-board-take T001 --by gone --pid $nu.pid --dir '($d)'" | ignore
    ai-board-take T002 --by me --pid $nu.pid --dir $d | ignore
    ai-board-take T003 --dir $d | ignore
    # a process that reuses the number of a dead one is not it
    ai-board-take T004 --by old --pid $nu.pid --dir $d | ignore
    let f = (ls ($d | path join board .claims T004) | get 0.name)
    open $f | update start 'another-boot:1' | save -f $f
    said 'take a dead one' (fails { ai-board-take T001 --dir $d })
    let r = (ai-board-release --dir $d)
    print ($r | reject since pid | table | lines | each {|l| $'    ($l)' } | str join "\n")
    assert equal ($r | select id released) [[id released]; [T001 true] [T002 false] [T003 false] [T004 true]]
    assert equal (ai-board --dir $d | select status rounds) [[status rounds]; [ready 0] [doing 0] [doing 0] [ready 0]]
    assert equal (ai-board-release T002 --dir $d | get 0.released) false
    assert equal (ai-board-release T003 --dir $d | get 0.released) true
    said 'elsewhere: hand in a live card' (^nu -n -c $"use ($BOARD) *; try { ai-board-hand-in T002 x --dir '($d)' | ignore } catch {|e| $e.msg }")
    # ten at once release one dead claim: once
    ^nu -n -c $"use ($BOARD) *; ai-board-take T001 --by gone --pid $nu.pid --dir '($d)'" | ignore
    let n = (1..10 | par-each --threads 10 { ^nu -n -c $"use ($BOARD) *; ai-board-release --dir '($d)' | where released | length" | into int } | math sum)
    assert equal $n 1
    said 'released by ten at once' $n
}

def test8 [] {
    let d = (project)
    ai-board-add 'mine' 'b' --dir $d --files [a.nu] | ignore
    ai-board-add 'other' 'b' --dir $d --size S | ignore
    ai-board-take T001 --by w --pid $nu.pid --dir $d | ignore
    $env.AI_CODE_DIR = $d
    $env.AI_BOARD_CARD = 'T001'
    let tool = {|name, args| do ($env.AI_TOOLS | get $name | get handler) $args {} }
    assert equal (do $tool board_list {}) 'T002 S code: other'
    assert ((do $tool board_card {}) has 'title: mine')
    said 'no such card' (do $tool board_card {id: T077})
    said 'empty note' (do $tool board_hand_in {done: x, measured: '', unfinished: ''})
    said 'hand in' (do $tool board_hand_in {done: x, measured: y, unfinished: nothing})
    assert equal (ai-board-card T001 --dir $d).status doing
    said 'one part' (do $tool board_split {parts: [{title: a, body: b, size: S}]})
    said 'bad size' (do $tool board_split {parts: [{title: a, body: b, size: XL} {title: a, body: b, size: S}]})
    said 'text for a list' (do $tool board_split {parts: 'two parts'})
    assert equal (ai-board --dir $d | length) 2
    said split (do $tool board_split {parts: [{title: a, body: b, size: S} {title: c, body: d, size: S, files: [c.nu]}]})
    said 'hand in after' (do $tool board_hand_in {done: x, measured: y, unfinished: nothing})
    said 'accept from a session' (fails { ai-board-accept T003 --dir $d })
    assert equal ($env.AI_TOOLS | columns | where {|t| $t starts-with 'board_' }) [board_list board_card board_split board_add board_hand_in]
    said 'add from a card session' (do $tool board_add {title: a, body: b, size: S, kind: code})
    assert equal (ai-board --dir $d | length) 4
}

def test9 [] {
    let d = (project)
    ai-board-add 'one' 'b' --dir $d | ignore
    ai-board-take T001 --dir $d | ignore
    ai-board-log T001 session --proposals [a.nu] --dir $d | ignore
    ai-board-hand-in T001 ok --dir $d | ignore
    'x' | save ($d | path join a.nu.proposed)
    said 'accept' (fails { ai-board-accept T001 --dir $d })
    mv ($d | path join a.nu.proposed) ($d | path join a.nu)
    assert equal (ai-board-accept T001 --dir $d | select status proposals) {status: done, proposals: []}
}

def test10 [] {
    let d = (project)
    # a card written with --contract keeps it through add, show and a status change
    ai-board-add 'rust card' 'b' --dir $d --contract nu-plugin-developer | ignore
    assert equal (ai-board-card T001 --dir $d | get contract) 'nu-plugin-developer'
    assert ((ai-board-show --dir $d) has 'rust card')
    ai-board-take T001 --by w --dir $d | ignore
    assert equal (ai-board-card T001 --dir $d | select status contract) {status: doing, contract: nu-plugin-developer}
    ai-board-hand-in T001 ok --dir $d | ignore
    assert equal (ai-board-card T001 --dir $d | select status contract) {status: review, contract: nu-plugin-developer}
    # a card written without the field still reads, as ''
    let f = ($d | path join board T002.md)
    "---\nid: T002\ntitle: old card\nstatus: ready\nsize: M\nkind: code\n---\n\nold brief\n" | save -f --raw $f
    assert equal (ai-board-card T002 --dir $d | get contract) ''
    said 'contract survives add, show and a status change' ok
}

def test11 [] {
    let d = (project)
    ai-board-add 'here already' 'b' --dir $d --status proposed | ignore
    $env.AI_CODE_DIR = $d
    $env.AI_BOARD_PLAN = 'nu-developer godot-developer'
    let tool = {|name, args| do ($env.AI_TOOLS | get $name | get handler) $args {} }
    assert equal (do $tool board_list {}) 'T001 proposed M code: here already'
    let card = {title: 'write the reader', body: 'the brief', size: S, kind: code}
    let r = (do $tool board_add ($card | merge {files: [a.nu], check: 'exit 0', contract: godot-developer}))
    said add $r
    assert ($r has T002)
    # a list written as text, and one id for a list; the card before it was added in this session
    do $tool board_add ($card | merge {title: 'use it', files: '["b.nu", "c.nu"]', after: T002}) | ignore
    assert equal (ai-board-card T002 --dir $d | select status files check contract) {status: proposed, files: [a.nu], check: 'exit 0', contract: godot-developer}
    assert equal (ai-board-card T003 --dir $d | select status files after contract) {status: proposed, files: [b.nu c.nu], after: [T002], contract: ''}
    assert equal (ai-board-next --dir $d) []
    said 'same title' (do $tool board_add $card)
    said 'unknown developer' (do $tool board_add ($card | merge {title: x, contract: nobody}))
    said 'unknown card' (do $tool board_add ($card | merge {title: x, after: [T099]}))
    said 'no body' (do $tool board_add ($card | merge {title: x, body: ' '}))
    assert equal (ai-board --dir $d | length) 3
    said 'accept from a plan' (fails { ai-board-accept T002 --dir $d })
}

def main [] {
    # the session's own card must not make ai-board-accept refuse in the tests
    $env.AI_BOARD_CARD = ''
    $env.AI_BOARD_PLAN = ''
    let tests = [
        [name run];
        ['1 next shows what may be taken' {|| test1 }]
        ['2 take, hand in, accept' {|| test2 }]
        ['3 split' {|| test3 }]
        ['4 return, and the third round' {|| test4 }]
        ['5 a body survives' {|| test5 }]
        ['6 many processes, one card each' {|| test6 }]
        ['7 dead claims' {|| test7 }]
        ["8 the model's tools" {|| test8 }]
        ['9 done only with its proposals settled' {|| test9 }]
        ['10 a card names its contract' {|| test10 }]
        ['11 the planner adds cards' {|| test11 }]
    ]
    for t in $tests { print $t.name; do $t.run }
    print $"($tests | length) passed"
}

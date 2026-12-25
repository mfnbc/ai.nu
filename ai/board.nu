# A task board as files: <project>/board/T001.md, one Markdown card each (YAML front matter, the brief, a log), readable
# by a person and by a model, tracked in git. A session takes a card, works on it and hands it in; a reviewer accepts
# it. This file is only the cards and stands alone; ai-work (work.nu) runs the model on them, and the model's own
# tools are in data/tools/board.nu.
#
# Status:  proposed -accept-> ready -take-> doing -hand-in-> review -accept-> done
#          review -return-> ready, one round more; the third round makes it blocked instead, for a person
#          doing or ready -split-> blocked, waiting for its parts (`after`): takeable again when they are all done
#          blocked -return-> ready with the rounds at 0: a person reopens it
# A held card has a folder board/.claims/<id> (made by mkdir, which only one of two processes can win) with one file
# saying who holds it. Commands return data and print nothing; every refusal says what would be allowed.

# The front matter: every card has all of these, in this order. `proposals` are the files a session left a
# <path>.proposed for, waiting for the reviewer.
const FRONT = {id: '', title: '', status: ready, size: M, kind: code, after: [], parent: '', files: [], check: '', contract: '', by: '', rounds: 0, proposals: []}
const STATUSES = [proposed ready doing review done blocked]
const SIZES = [S M L]
const KINDS = [code analysis docs]
const MAX_ROUNDS = 3

def board-dir [dir?: path] { $dir | default (pwd) | path expand | path join board }
def claim-dir [board: path, id: string] { $board | path join .claims $id }
def fail [msg: string] { error make --unspanned {msg: $msg} }
def id-number [id: string] { $id | str substring 1.. | into int }

def one-of [what: string, value: string, allowed: list<string>] {
    if $value not-in $allowed { fail $"($what) '($value)' is not one of ($allowed | str join ', ')" }
}

# The card files' ids, in order.
def card-ids [board: path] {
    if not ($board | path exists) { return [] }
    ls $board | get name | path basename | parse --regex '^(?<id>T\d{3,})\.md$' | get id | sort-by {|id| id-number $id }
}

def read-card [board: path, id: string] {
    let f = ($board | path join $"($id).md")
    if $id !~ '^T\d{3,}$' or not ($f | path exists) {
        let ids = (card-ids $board)
        fail $"no card ($id) in ($board): (if ($ids | is-empty) { 'the board is empty' } else { $"the cards are ($ids | first) to ($ids | last)" })"
    }
    # three parts at most, so a line of --- in the body stays in the body
    let parts = (open --raw $f | decode utf-8 | split row -n 3 -r '(?m)^---\n')
    let front = (if ($parts | length) == 3 and $parts.0 == '' { try { $parts.1 | from yaml } catch { null } } else { null })
    if ($front | describe -d).type != record { fail $"($f) has no readable front matter \(YAML between two --- lines)" }
    # a card written by hand may lack a field, or give one path where a list is meant
    let list = {|v| if ($v | describe) =~ '^(list|table)' { $v } else if $v in [null ''] { [] } else { [$v] } }
    let card = ($FRONT | merge ($front | transpose k v | where v != null and k in ($FRONT | columns) | reduce --fold {} {|x, acc| $acc | insert $x.k $x.v })
        | update after {|c| do $list $c.after } | update files {|c| do $list $c.files } | update proposals {|c| do $list $c.proposals }
        | update id $id | insert body $parts.2)
    one-of $"($id): status" $card.status $STATUSES
    one-of $"($id): size" $card.size $SIZES
    $card
}

def card-text [card: record] { $"---\n($card | reject body | to yaml | str trim -r)\n---\n($card.body)" }

# A card is written beside its place and moved into it, so a reader never sees half of one.
def write-card [board: path, card: record] {
    let tmp = (mktemp --tmpdir-path $board $".($card.id).XXXXXXXX")
    card-text $card | save -f --raw $tmp
    ^mv -f -- $tmp ($board | path join $"($card.id).md")
}

# One log line. Server addresses and keys are taken out: an error message can carry them, and cards are committed.
def log-line [who: string, event: string] {
    let text = ($event | str replace -ra '\s*[\r\n]+\s*' ' ' | str replace -ra 'https?://[^\s"\x27)]+' '<url>'
        | str replace -ra '\b\d{1,3}(\.\d{1,3}){3}(:\d+)?\b' '<address>' | str replace -ra '\bsk-[\w-]+' '<key>' | str trim)
    $"- (date now | format date '%Y-%m-%d %H:%M:%S') ($who): ($text)\n"
}

def logged [card: record, who: string, event: string] {
    let sep = (if ($card.body | str ends-with "\n") or $card.body == '' { '' } else { "\n" })
    let head = (if $card.body =~ '(?m)^## Log$' { '' } else { "\n## Log\n" })
    $card | update body $"($card.body)($sep)($head)(log-line $who $event)"
}

# --- claims

# What tells a process from a later one with the same number: this boot and the process's start tick. '' when it is gone
# (or a zombie).
export def process-start [pid: int] {
    let stat = (try { open --raw $"/proc/($pid)/stat" | into string } catch { return '' })
    let f = ($stat | str replace -r '(?s)^.*\) ' '' | split row ' ')
    if $f.0 == Z { '' } else { $"(open --raw /proc/sys/kernel/random/boot_id | str trim):($f.19)" }
}

# The claim on a card: {id, file, by, pid, start, time, state}; null when there is none. state: `live`; `dead` (its
# process is gone); `hand` (taken by hand: no process to look at); `unwritten` (its file is not there: just being made,
# or cut off while being made).
def read-claim [board: path, id: string] {
    let d = (claim-dir $board $id)
    let none = {id: $id, file: '', by: '', pid: null, start: '', time: null, state: unwritten}
    let f = (try { ls $d | get name | where {|n| $n ends-with '.nuon' } | get -o 0 } catch { return null })
    if $f == null { return $none }
    let c = (try { open $f } catch { return $none })
    $c | insert id $id | insert file $f | insert state (if $c.pid == null { 'hand' } else if (process-start $c.pid) == $c.start { 'live' } else { 'dead' })
}

# Take the claim or fail saying who has it.
def claim [board: path, id: string, by: string, pid?: int] {
    let claims = ($board | path join .claims)
    if not ($claims | path exists) {
        ^mkdir -p -- $claims
        "*\n" | save -f --raw ($claims | path join .gitignore)
    }
    let d = (claim-dir $board $id)
    if (^mkdir -- $d | complete).exit_code != 0 {
        let c = (read-claim $board $id)
        fail $"($id) is already taken(if ($c.by? | default '') != '' { $' by ($c.by) since ($c.time)' }): take another card(if $c.state? == 'dead' { ' (its process is gone: ai-board-release frees it)' })"
    }
    # the file's own name is the claim's identity: see ai-board-release
    {by: $by, pid: $pid, start: (if $pid == null { '' } else { process-start $pid }), time: (date now | format date '%Y-%m-%d %H:%M:%S')}
        | to nuon | save --raw ($d | path join $"(random chars --length 12).nuon")
}

def unclaim [board: path, id: string] { ^rm -rf -- (claim-dir $board $id) }

# A card another live process is working on is not to be moved from here.
def not-held-elsewhere [board: path, id: string] {
    let c = (read-claim $board $id)
    if $c != null and $c.state == live and $c.pid != $nu.pid { fail $"($id) is being worked on by ($c.by) \(process ($c.pid)): wait for it to hand the card in" }
}

# What keeps a card from being taken; '' when nothing does. `done`: the ids that are done.
def obstacle [card: record, done: list<string>] {
    let waiting = ($card.after | where {|a| $a not-in $done })
    let waits = $"($card.id) waits for ($waiting | str join ', '), not done yet"
    match $card.status {
        ready => (if ($waiting | is-empty) { '' } else { $waits })
        # blocked with parts to wait for is a split card; blocked by its rounds, or by hand, is for a person
        blocked => (if ($card.after | is-empty) or $card.rounds >= $MAX_ROUNDS { $"($card.id) is blocked after ($card.rounds) rounds: a person reopens it with ai-board-return" } else if ($waiting | is-empty) { '' } else { $waits })
        proposed => $"($card.id) is proposed: a reviewer accepts it first \(ai-board-accept)"
        _ => $"($card.id) is ($card.status): only a ready card can be taken"
    }
}

def done-ids [cards: list] { $cards | where status == done | get id }

# --- commands

# The cards, in order of id: id, title, status, size, kind, after, by, rounds. --full: every field and the body.
export def ai-board [--dir(-d): path, --full] {
    let board = (board-dir $dir)
    let cards = (card-ids $board | each {|id| read-card $board $id })
    if $full or ($cards | is-empty) { $cards } else { $cards | select id title status size kind after by rounds }
}

# One card as a record: the front matter's fields, and body (the brief and its log).
export def ai-board-card [id: string, --dir(-d): path] { read-card (board-dir $dir) $id }

# The board as text, grouped by status.
export def ai-board-show [--dir(-d): path] {
    let cards = (ai-board --dir $dir)
    if ($cards | is-empty) { return 'The board is empty: ai-board-add makes a card.' }
    [doing review ready blocked proposed done] | each {|s|
        let cs = ($cards | where status == $s)
        if ($cs | is-empty) { null } else {
            $cs | each {|c|
                let notes = ([(if $c.by != '' { $c.by }) (if ($c.after | is-not-empty) and $s != done { $"after ($c.after | str join ' ')" }) (if $c.rounds > 0 { $"round ($c.rounds + 1)" })] | compact | str join ', ')
                $"  ($c.id) ($c.size) ($c.kind | fill -w 8) ($c.title | str substring -g 0..<70)(if $notes != '' { $'  [($notes)]' })"
            } | prepend $"($s | str uppercase) \(($cs | length))" | str join "\n"
        }
    } | compact | str join "\n"
}

# Write a new card with the next free id and return it.
export def ai-board-add [
    title: string
    body: string                     # the brief: what to do, where to start, what must not change
    --dir(-d): path
    --size: string = 'M'             # S, M or L
    --kind: string = 'code'          # code, analysis or docs
    --after: list<string> = []       # cards that must be done first
    --parent: string = ''
    --files: list<string> = []       # paths to start from
    --check: string = ''             # one command that proves it: Nushell, run in the project with the proposals applied
    --contract: string = ''          # the contract (system prompt) for this card's session; overrides ai-work --contract
    --status: string = 'ready'
    --by: string = 'reviewer'
] {
    let board = (board-dir $dir)
    one-of size $size $SIZES
    one-of kind $kind $KINDS
    one-of status $status [ready proposed]
    if ($title | str trim) == '' { fail 'a card needs a title' }
    mkdir $board
    let ids = (card-ids $board)
    let missing = ($after | append (if $parent != '' { [$parent] } else { [] }) | where {|a| $a not-in $ids })
    if ($missing | is-not-empty) { fail $"no such card: ($missing | str join ', ')" }
    let card = ($FRONT | merge {title: ($title | str replace -ra '\s+' ' ' | str trim), status: $status, size: $size, kind: $kind, after: $after, parent: $parent, files: $files, check: $check, contract: $contract}
        | insert body $body)
    let card = (logged $card $by $"added as ($status)")
    # two at once may want the same number: a hard link, unlike a move, fails when the name is taken
    let tmp = (mktemp --tmpdir-path $board .new.XXXXXXXX)
    mut n = (if ($ids | is-empty) { 1 } else { (id-number ($ids | last)) + 1 })
    mut id = ''
    loop {
        $id = $"T($n | fill -a r -c '0' -w 3)"
        card-text ($card | update id $id) | save -f --raw $tmp
        let r = (^ln -T -- $tmp ($board | path join $"($id).md") | complete)
        if $r.exit_code == 0 { break }
        if not ($board | path join $"($id).md" | path exists) { ^rm -f -- $tmp; fail $"cannot write a card in ($board): ($r.stderr | str trim)" }
        $n += 1
    }
    ^rm -f -- $tmp
    read-card $board $id
}

# The cards that may be taken now, smallest first, then by id.
export def ai-board-next [--dir(-d): path, --full] {
    let cards = (ai-board --dir $dir --full)
    let done = (done-ids $cards)
    let free = ($cards | where {|c| (obstacle $c $done) == '' }
        | sort-by {|c| $SIZES | enumerate | where item == $c.size | get 0.index } {|c| id-number $c.id })
    if $full or ($free | is-empty) { $free } else { $free | select id title status size kind after by rounds }
}

# Take a card: ready -> doing. Of two processes that try, one gets it. --pid: the process that works on it, so that its
# claim can be told dead when it dies; without it the claim is by hand, and only released by name.
export def ai-board-take [id: string, --by: string = 'hand', --pid: int, --dir(-d): path] {
    let board = (board-dir $dir)
    let check = {|| let cards = (ai-board --dir $dir --full); obstacle (read-card $board $id) (done-ids $cards) }
    let no = (do $check)
    if $no != '' { fail $no }
    claim $board $id $by $pid
    # read again now that it is ours: another may have taken it and handed it in between the look and the claim
    let no = (try { do $check } catch {|e| $e.msg })
    if $no != '' { unclaim $board $id; fail $no }
    let card = (logged (read-card $board $id | update status doing | update by $by) $by taken)
    write-card $board $card
    $card
}

# Add a line to a card's log; --proposals adds to the files it has proposals waiting for.
export def ai-board-log [id: string, event: string, --by: string = 'reviewer', --proposals: list<string> = [], --dir(-d): path] {
    let board = (board-dir $dir)
    let card = (read-card $board $id)
    let card = (logged ($card | update proposals ($card.proposals | append $proposals | uniq)) $by $event)
    write-card $board $card
    $card
}

# Hand a card in: doing -> review, the note in its log.
export def ai-board-hand-in [id: string, note: string, --dir(-d): path] {
    let board = (board-dir $dir)
    let card = (read-card $board $id)
    if $card.status != doing { fail $"($id) is ($card.status): only a card that is being done \(doing) can be handed in" }
    if ($note | str trim) == '' { fail 'a hand-in needs a note: what was done, what was measured, what is unfinished' }
    not-held-elsewhere $board $id
    let card = (logged ($card | update status review | update by '') $card.by $"handed in: ($note)")
    write-card $board $card
    unclaim $board $id
    $card
}

# Split a card into smaller ones: parts is a table {title, body, size, files?}. The parts are proposed, for a reviewer to
# accept; the card waits for them (blocked, `after` their ids). A part has the card's kind and contract, and its files when
# it names none.
export def ai-board-split [id: string, parts: table, --by: string = 'reviewer', --dir(-d): path] {
    let board = (board-dir $dir)
    let card = (read-card $board $id)
    if $card.status not-in [doing ready] { fail $"($id) is ($card.status): only a ready card or one being done can be split" }
    if ($parts | length) < 2 { fail 'a split needs two parts or more' }
    for p in ($parts | enumerate) {
        if ($p.item.title? | default '' | str trim) == '' or ($p.item.body? | default '' | str trim) == '' { fail $"part ($p.index + 1) needs a title and a body" }
        one-of $"part ($p.index + 1): size" ($p.item.size? | default S) $SIZES
    }
    not-held-elsewhere $board $id
    # a card nobody holds is claimed while it is being split, so nobody takes it meanwhile
    if $card.status == ready {
        claim $board $id $by $nu.pid
        if (read-card $board $id).status != ready { unclaim $board $id; fail $"($id) was taken just now" }
    }
    let ids = ($parts | each {|p|
        (ai-board-add $p.title $p.body --dir $dir --size ($p.size? | default S) --kind $card.kind --contract $card.contract --parent $id --by $by --status proposed
            --files (if ($p.files? | default [] | is-empty) { $card.files } else { $p.files })).id })
    let card = (logged ($card | update status blocked | update by '' | update after $ids) $by $"split into ($ids | str join ', '), proposed: waits for them")
    write-card $board $card
    unclaim $board $id
    $card
}

# Accept: a card in review is done, a proposed card is ready. For a reviewer: not possible inside a model's session.
export def ai-board-accept [id: string, --by: string = 'reviewer', --dir(-d): path] {
    if ($env.AI_BOARD_CARD? | default '') != '' or ($env.AI_BOARD_PLAN? | default '') != '' { fail 'only a reviewer accepts a card, not the session working on one or planning' }
    let board = (board-dir $dir)
    let card = (read-card $board $id)
    let to = (match $card.status { review => 'done', proposed => 'ready', _ => { fail $"($id) is ($card.status): only a card in review \(-> done) or a proposed one \(-> ready) can be accepted" } })
    # what comes after this card starts from the project's files, so its proposals are settled first
    let waiting = ($card.proposals | where {|p| $board | path dirname | path join $"($p).proposed" | path exists })
    if $to == done and ($waiting | is-not-empty) { fail $"($id) has proposals waiting: apply \(mv) or delete ($waiting | each {|p| $"($p).proposed" } | str join ', '), then accept" }
    let card = (logged ($card | update status $to | update proposals (if $to == done { [] } else { $card.proposals })) $by $"accepted: ($to)")
    write-card $board $card
    $card
}

# Send a card back to ready with the reason in its log. From review or doing it costs a round, and the third makes the
# card blocked, for a person; --no-round when the card is not at fault (a server that went away). From blocked it
# reopens the card: rounds 0, and it no longer waits for parts of its own that nobody accepted.
export def ai-board-return [id: string, reason: string, --by: string = 'reviewer', --no-round, --dir(-d): path] {
    let board = (board-dir $dir)
    let card = (read-card $board $id)
    if $card.status not-in [review doing blocked] { fail $"($id) is ($card.status): only a card in review, being done or blocked can go back to ready" }
    if ($reason | str trim) == '' { fail 'a return needs a reason: it is what the next session starts from' }
    not-held-elsewhere $board $id
    let card = (if $card.status == blocked {
        let cards = (ai-board --dir $dir --full)
        let unwanted = ($card.after | where {|a| let c = ($cards | where id == $a | get -o 0); $c == null or ($c.parent == $id and $c.status == proposed) })
        logged ($card | update status ready | update rounds 0 | update after ($card.after | where {|a| $a not-in $unwanted })) $by $"reopened: ($reason)"
    } else {
        let rounds = ($card.rounds + (if $no_round { 0 } else { 1 }))
        let stop = (not $no_round and $rounds >= $MAX_ROUNDS)
        let c = (logged ($card | update status (if $stop { 'blocked' } else { 'ready' }) | update by '' | update rounds $rounds) $by $"returned: ($reason)")
        if $stop { logged $c $by $"blocked after ($rounds) rounds: a person looks at it, then ai-board-return reopens it" } else { $c }
    })
    write-card $board $card
    unclaim $board $id
    $card
}

# Free the cards whose session died: each goes from doing back to ready, without a round. Returns every claim with
# what was done about it; a live one is never touched. A claim taken by hand has no process to look at, so it is
# released only when its card is named.
export def ai-board-release [id?: string, --dir(-d): path] {
    let board = (board-dir $dir)
    let claims = ($board | path join .claims)
    if not ($claims | path exists) { return [] }
    let ids = (ls $claims | where type == dir | get name | path basename | where {|i| $id == null or $i == $id })
    $ids | each {|i|
        let c = (read-claim $board $i)
        if $c == null { return null }
        let row = {id: $i, by: $c.by, pid: $c.pid, since: $c.time, released: false, why: ''}
        if $c.state == live { return ($row | update why 'its process is alive') }
        if $c.state == hand and $id == null { return ($row | update why 'taken by hand: name the card to release it') }
        if $c.state == unwritten and (date now) - (try { ls -D (claim-dir $board $i) | get 0.modified } catch { date now }) < 1min { return ($row | update why 'just being taken') }
        # of two releasing at once, one can move this claim's file aside; and if the card was freed and taken again
        # since we looked, the new claim's file has another name and this fails
        if $c.state != unwritten and (^mv -T -- $c.file $"($c.file).released" | complete).exit_code != 0 { return ($row | update why 'already released') }
        let card = (try { read-card $board $i } catch { null })
        if $card != null and $card.status == doing {
            write-card $board (logged ($card | update status ready | update by '') 'release' $"back to ready: ($card.by) did not finish \(its process is gone, or it was released by hand)")
        }
        unclaim $board $i
        $row | update released true | update why (if $c.state == hand { 'released by name' } else { 'its process is gone' })
    } | compact
}

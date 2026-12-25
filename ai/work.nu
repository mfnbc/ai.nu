# The task board's sessions (board.nu). ai-plan: the planner reads the project and adds proposed cards. ai-work: takes a
# card, runs ai-code on it, puts what came of it on the card. Neither accepts a card or applies a proposal: both are the
# reviewer's.
use board.nu *
use code.nu [ai-code]
use dispatch.nu [ask-dispatcher developers project-contracts]
use data/tools/scratch.nu [proposal-scratch]

def cut [n: int] { let t = $in; if ($t | str length -g) > $n { $"($t | str substring -g 0..<$n)…" } else { $t } }

# The files a card's session may write to: two such sessions at once, or one on top of a proposal not yet reviewed,
# would mix their changes in one <path>.proposed. An analysis writes nothing.
def shares-files [card: record, others: list] {
    if $card.kind == analysis { return [] }
    $others | where {|o| $o.id != $card.id and $o.kind != analysis }
        | where {|o| let theirs = (match $o.status { doing => ($o.files | append $o.proposals), review => $o.proposals, _ => [] })
            $card.files | append $card.proposals | any {|f| $f in $theirs } }
}

# The dispatcher picks one of the cards and who takes it: {id, contract, reason}. When it gives no usable answer, the
# first card, and '' for the contract.
def choose [cards: list, purpose: string, contracts: path] {
    let list = ($cards | each {|c| {id: $c.id, title: $c.title, size: $c.size, kind: $c.kind, round: ($c.rounds + 1),
        summary: ($c.body | split row "\n## Log\n" | first | str replace -ra '\s+' ' ' | str trim | cut 300)} })
    let a = (ask-dispatcher $list (developers $contracts) --contracts $contracts --purpose $purpose --tag 'ai-work choose')
    if $a.card != '' { {id: $a.card, contract: $a.contract, reason: $a.reason} } else { {id: $cards.0.id, contract: '', reason: 'no usable choice from the model: the first card'} }
}

# The next card, taken for this process, with the contract it is to be done under; null when there is none left to take.
def take-next [root: path, tried: list<string>, purpose: string, contract: string, contracts: path, choose: bool, quiet: bool] {
    loop {
        let all = (ai-board --dir $root --full)
        let ready = (ai-board-next --dir $root --full | where {|c| $c.id not-in $tried })
        let free = ($ready | where {|c| shares-files $c $all | is-empty })
        if ($free | is-empty) {
            if ($ready | is-not-empty) and not $quiet { print -e $"($ready | get id | str join ', '): ready, but another card that is being done or reviewed has proposals for the same files" }
            return null
        }
        # one card alone still needs a developer when it names none
        let pick = (if $choose and (($free | length) > 1 or $free.0.contract == '') { choose $free $purpose $contracts } else { {id: $free.0.id, contract: '', reason: ''} })
        # another worker may have been faster: then look again
        let card = (try { ai-board-take $pick.id --by $"ai-work ($purpose)" --pid $nu.pid --dir $root } catch { null })
        if $card == null { sleep (random int 50..300 | into duration --unit ms); continue }
        # two workers can take two cards on one file in the same moment; each has written its own before it looks here,
        # so at least one sees the other and steps back
        let clash = (shares-files $card (ai-board --dir $root --full | where status == doing))
        if ($clash | is-empty) {
            # the card's own contract, else the dispatcher's choice, else --contract
            let contract = ([$card.contract $pick.contract $contract] | where {|c| $c != '' } | first)
            let card = (if $pick.reason == '' { $card } else { ai-board-log $card.id $"chosen, for ($contract): ($pick.reason)" --by $card.by --dir $root })
            return ($card | update contract $contract)
        }
        ai-board-return $card.id $"($clash | get id | str join ', ') was taken at the same moment and starts from the same files" --by $card.by --no-round --dir $root
        sleep (random int 200..2000 | into duration --unit ms)
    }
}

# What the model is given: the card, its history when it has one, and how a card ends.
def card-task [card: record, tries: bool] {
    let parts = ($card.body | split row "\n## Log\n")
    let events = ($parts | skip 1 | str join "\n" | lines | where {|l| $l =~ '(handed in|returned|check|reopened): ' } | last 6)
    [$"($card.id) ($card.title)"
     $"This is card ($card.id) of the project's task board \(size ($card.size), ($card.kind))."
     ($parts | first | str trim)
     (if ($card.after | is-not-empty) { $"Done before this card: ($card.after | str join ', ') \(board_card shows each). Do only what they leave open." })
     (if ($events | is-not-empty) { $"What happened to this card before, the last line most recent. A line `returned` says what is still wrong or missing: start there:\n($events | str join "\n")" })
     (if ($card.proposals | is-not-empty) { $"Proposals of an earlier round are waiting for: ($card.proposals | str join ', '). Your edits build on them; read <path>.proposed to see them." })
     (if $card.check != '' { $"The card's check, which must pass with your proposals applied: `($card.check)`(if $tries { '. It runs after each of your proposals.' })" })
     (if $card.kind == analysis { "How it ends: with your answer, which goes on the card for the reviewer." } else { "How it ends: when the work is proposed and tried, call board_hand_in, then answer briefly." })
     "If the card is too big for one session or is really several tasks, call board_split early instead."
    ] | compact | str join "\n\n"
}

# A card's check, run in a fresh copy of the project with these proposals applied (the session's own copy is gone by
# now): {ok, text}.
def run-check [root: path, check: string, proposals: list<string>, limit: duration] {
    let session = $"check-(random chars --length 10)"
    let list = ($nu.cache-dir | path join ai-code sessions $"($session).txt")
    mkdir ($list | path dirname)
    $proposals | str join (char newline) | save -f --raw $list
    let secs = ($limit / 1sec | math ceil)
    let sc = (with-env {AI_CODE_SESSION: $session} { proposal-scratch $root run })
    let r = (with-env {AI_CODE_REAL_DIR: $root} { do { cd $sc.path; ^timeout -k 5 $secs nu -c $check } | complete })
    # rm does not follow the links to real data the copy may hold
    ^rm -rf -- $sc.path
    rm -f $list
    let last = ($"($r.stdout)\n($r.stderr)" | ansi strip | lines | where {|l| ($l | str trim) != '' } | last 8 | str join ' | ' | cut 700)
    let how = (if $r.exit_code == 0 { 'PASS' } else if $r.exit_code in [124 137] { $"FAIL \(stopped after ($limit))" } else { $"FAIL \(exit ($r.exit_code))" })
    {ok: ($r.exit_code == 0), text: $"($how), ($proposals | length) proposal\(s) applied: ($last)"}
}

# Work on the board's cards with the local model: take the next card (--choose: the dispatcher picks), run ai-code on it, and
# put the result on the card, with its check run. A card that names a contract (--contract on ai-board-add) is run with
# that one; for the others --choose picks one too, and without it they get --contract. A session that finished goes to review; one whose turns ran out goes back
# to ready, a round more, with its closing account for the next session to start from and its proposals kept. One row per card: {card, title, outcome, check, proposals, turns, log}. Several
# workers may run on one board. First it frees the cards of workers that died.
export def ai-work [
    --dir(-d): path              # the project whose board it is (default: the current directory)
    --purpose(-u): string = 'reasoner'
    --contract(-c): string = 'nu-developer'   # the contract for cards that do not name one of their own
    --contracts: string          # the project's contracts (default: $env.AI_CONTRACTS, else <project>/contracts); ai.nu's are found after them
    --max-cards(-n): int = 1     # stop after this many cards
    --choose                     # the dispatcher picks among the cards that may be taken, and the contract of one that names none
    --allow-run                  # as for ai-code: the model may run its proposals in a copy; the card's check is then run after each
    --max-turns: int
    --no-think
    --check-timeout: duration = 10min
    --max-wait: duration         # after this long waiting for the server's turn, give up and fail
    --no-turn                    # run without waiting for the server's turn
    --quiet(-q)
] {
    let root = ($dir | default (pwd) | path expand)
    let contracts = (project-contracts $root $contracts)
    let freed = (ai-board-release --dir $root | where released)
    if ($freed | is-not-empty) and not $quiet { print -e $"freed, their workers were gone: ($freed | get id | str join ', ')" }
    mut rows = []
    while ($rows | length) < $max_cards {
        # an empty board does not queue
        let tried = ($rows | each {|r| $r.card })
        if (ai-board-next --dir $root --full | where {|c| $c.id not-in $tried } | is-empty) { break }
        # The card is taken and worked on in one turn: a card is not `doing` while its worker waits. The log, the check
        # and the hand-in come after it and need no server.
        let work = {||
            let card = (take-next $root $tried $purpose $contract $contracts $choose $quiet)
            if $card == null { null } else {
                if not $quiet { print -e $"(ansi cyan)($card.id) ($card.title)(ansi reset)" }
                let waiting = ($card.proposals | where {|p| $root | path join $"($p).proposed" | path exists })
                let card = ($card | update proposals $waiting)
                let files = ($card.files | append $waiting | uniq | each {|f| if $f in $waiting { $"($f).proposed" } else { $f } }
                    | where {|f| ($root | path join $f | path type) != dir })
                let try_code = (if $allow_run and $card.check != '' { $card.check })
                let r = (try {
                    with-env {AI_BOARD_CARD: $card.id, AI_BOARD_PLAN: ''} {
                        (ai-code (card-task $card ($try_code != null)) --dir $root --files $files --purpose $purpose --contract $card.contract --contracts $contracts --start-from $waiting --analysis=($card.kind == analysis)
                            --max-turns $max_turns --allow-run=$allow_run --try $try_code --no-think=$no_think --quiet=$quiet --no-turn)
                    }
                } catch {|e| {error: $e.msg} })
                {card: $card, r: $r, waited: (if $no_turn { 0sec } else { $env.AI_TURN | from nuon | get waited })}
            }
        }
        let done = (if $no_turn { do $work } else { ai-turn $purpose $work --dir $root --max-wait=$max_wait })
        if $done == null { break }
        let card = $done.card
        let r = $done.r
        let id = $card.id
        let waiting = $card.proposals
        if $r.error? != null {
            # the server or the set-up, not the card: no round, and no further card
            let status = (ai-board-card $id --dir $root).status
            if $status == doing { ai-board-return $id $"the session broke off \(the server or the set-up, not the card): ($r.error)" --by $card.by --no-round --dir $root }
            $rows ++= [{card: $id, title: $card.title, outcome: 'session failed: stopped', check: '', proposals: [], turns: 0, log: '', waited: $done.waited}]
            break
        }
        let mine = ($r.proposals | get -o path | default [] | each {|p| $p | str replace -r '(\.proposed)+$' '' } | uniq)
        let proposals = ($waiting | append $mine | uniq)
        let row = {card: $id, title: $card.title, outcome: '', check: '', proposals: $proposals, turns: $r.turns, log: $r.log, waited: $done.waited}
        let log = {|event: string| ai-board-log $id $event --by $card.by --proposals $mine --dir $root | ignore }
        do $log $"session: (if $r.finished { 'finished' } else { 'NOT finished' }), ($r.turns) turns, proposals: (if ($mine | is-empty) { 'none' } else { $mine | str join ', ' }), log: ($r.log | str replace $nu.home-dir '~')"
        if ($r.recurring_errors | is-not-empty) {
            do $log $"recurring errors, perhaps the environment's: ($r.recurring_errors | each {|e| $'($e.count)x ($e.error)' } | str join ' | ' | cut 600)"
        }
        if (ai-board-card $id --dir $root).status != doing {
            $rows ++= [($row | update outcome split)]
            continue
        }
        let check = (if $card.check == '' or (not $r.finished and ($proposals | is-empty)) { '' } else {
            let k = (try { run-check $root $card.check $proposals $check_timeout } catch {|e| {ok: false, text: $"FAIL \(it could not be run): ($e.msg)"} })
            do $log $"check: ($k.text)"
            if $k.ok { 'pass' } else { 'fail' }
        })
        # an analysis is its answer; for a change, the note the model handed in
        let note = (open $r.log | get tools | where {|t| $t.tool == board_hand_in and ($t.result starts-with 'Noted') } | get -o args | default [] | last 1 | get -o 0)
        let said = (if $note != null and $card.kind != analysis { $"done: ($note.done) | measured: ($note.measured) | unfinished: ($note.unfinished)" } else { $r.answer } | cut 1500)
        if $r.finished {
            ai-board-hand-in $id $said --dir $root
            $rows ++= [($row | update outcome review | update check $check)]
        } else {
            let c = (ai-board-return $id $said --by $card.by --dir $root)
            $rows ++= [($row | update outcome $"not finished: ($c.status), rounds ($c.rounds)" | update check $check)]
        }
    }
    $rows
}

# Plan a goal: the `planner` contract reads the project and adds cards to its board, all `proposed`: ai-board-accept
# makes one ready, deleting its file refuses it. Returns {cards, finished, answer, log}; finished is false when the turns
# ran out, so the plan may lack cards.
export def ai-plan [
    goal: string
    --dir(-d): path              # the project (default: the current directory)
    --files(-f): list<string> = []   # files to put in front of the planner
    --purpose(-u): string = 'reasoner'
    --max-turns: int
    --allow-run                  # as for ai-code
    --max-wait: duration         # after this long waiting for the server's turn, give up and fail
    --no-turn                    # run without waiting for the server's turn
] {
    let root = ($dir | default (pwd) | path expand)
    let contracts = (project-contracts $root)
    let devs = (developers $contracts)
    let task = $"($goal)\n\nThe developers a card's `contract` may name:\n($devs | each {|d| $'- ($d.name): ($d.description)' } | str join (char newline))"
    # AI_BOARD_PLAN offers the planner's tools, and holds the names board_add accepts
    let r = (with-env {AI_BOARD_PLAN: ($devs | get name | str join ' '), AI_BOARD_CARD: ''} {
        ai-code $task --dir $root --files $files --purpose $purpose --contract planner --contracts $contracts --max-turns $max_turns --allow-run=$allow_run --max-wait=$max_wait --no-turn=$no_turn
    })
    let ids = (open $r.log | get tools | where tool == board_add | get result | parse --regex '^Added (?<id>T\d+)' | get id)
    {cards: (ai-board --dir $root --full | where id in $ids | reject body), finished: $r.finished, answer: $r.answer, log: $r.log}
}

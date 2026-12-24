# The model's side of the task board (../../board.nu), in a session that works on a card (ai-work sets AI_BOARD_CARD to
# its id): see the cards, split its own, say what it hands in; or in one that plans (ai-plan sets AI_BOARD_PLAN to the
# developers' names): see the cards, add proposed ones. Taking a card is ai-work's part and accepting one is the
# reviewer's: there is no tool for either.
use ../../config.nu *
use ../../board.nu [ai-board ai-board-next ai-board-add ai-board-card ai-board-split]

def code-dir [] { $env.AI_CODE_DIR? | default (pwd) | path expand }
def own-card [] { $env.AI_BOARD_CARD? | default '' }
def plan-developers [] { $env.AI_BOARD_PLAN? | default '' | split row ' ' | where {|n| $n != '' } }

# What a model says of a new card, whether it adds one or splits its own.
const CARD_FIELDS = {
    title: {type: string, description: "What this card does, in a few words, as an imperative"}
    body: {type: string, description: "Its brief for someone who has not seen this session: goal, context (files, line ranges), acceptance criteria, what must not change"}
    size: {type: string, enum: [S M L]}
    files: {type: array, items: {type: string}, description: "The files it starts from"}
}

# A list the model may have written as text, or as its one item.
def as-list [] {
    let v = $in
    if $v in [null ''] { return [] }
    if ($v | describe) != string { return $v }
    let l = (try { $v | from json } catch { null })
    if ($l | describe) =~ '^(list|table)' { $l } else { [$v] }
}

export-env {
    ai-config-env-tools board_list {
        schema: {
            description: "The project's task board: the cards that may be taken now (id, size, kind, title), smallest first. Your session already has its own card; this shows what else is planned. When you are planning: every card that is not done, with its status."
            parameters: {type: object, properties: {}, required: []}
        }
        handler: {|x, ctx|
            # a planner must see what is proposed or waiting already, or it plans it again
            if (plan-developers | is-not-empty) {
                let open = (ai-board --dir (code-dir) | where status != done)
                return (if ($open | is-empty) { 'The board has no open cards.' } else { $open | each {|c| $"($c.id) ($c.status) ($c.size) ($c.kind): ($c.title)" } | str join "\n" })
            }
            let free = (ai-board-next --dir (code-dir))
            if ($free | is-empty) { return $"No other card is ready. Go on with your own, (own-card)." }
            $free | each {|c| $"($c.id) ($c.size) ($c.kind): ($c.title)" } | str join "\n"
        }
    }
    ai-config-env-tools board_card {
        schema: {
            description: "One card of the task board, whole: its fields, its brief and its log (what earlier sessions did, why it was returned). Your own card is already whole in your task; this is for the others."
            parameters: {type: object, properties: {id: {type: string, description: "The card's id, e.g. T004"}}, required: []}
        }
        handler: {|x, ctx|
            let id = ($x.id? | default '' | if $in == '' { own-card } else { $in })
            try { let c = (ai-board-card $id --dir (code-dir)); $"($c | reject body | to yaml)\n($c.body)" } catch {|e| $"($e.msg). board_list shows the cards that are ready." }
        }
    }
    ai-config-env-tools board_split {
        schema: {
            description: "Suggest splitting YOUR card into smaller ones, when it is too big for one session or is really several tasks. A reviewer accepts or changes the parts; your card then waits for them, and this session is over. Split before you have proposed much, not after."
            parameters: {type: object, properties: {
                parts: {type: array, description: "Two parts or more, in the order they should be done", items: {type: object, properties: $CARD_FIELDS, required: [title body size]}}
            }, required: [parts]}
        }
        handler: {|x, ctx|
            let parts = ($x.parts? | as-list)
            if ($parts | describe) !~ '^(table|list<record|list<any)' or ($parts | is-empty) { return "Not split: `parts` must be a list of {title, body, size}. Call board_split again with two parts or more, or go on with the card." }
            try {
                let parts = ($parts | each {|p| $p | upsert files ($p.files? | as-list) })
                let c = (ai-board-split (own-card) $parts --by model --dir (code-dir))
                $"Split into ($c.after | str join ', '). A reviewer decides on them. Stop here: propose nothing more, and answer in a sentence why you split it."
            } catch {|e| $"Not split: ($e.msg). Correct that and call board_split again, or go on with the card." }
        }
    }
    ai-config-env-tools board_add {
        schema: {
            description: "Add one card to the task board, as proposed: a reviewer accepts it. Returns its id, which later cards may name in `after`."
            parameters: {type: object, properties: ($CARD_FIELDS | merge {
                kind: {type: string, enum: [code analysis docs]}
                after: {type: array, items: {type: string}, description: "Ids of the cards that must be done first"}
                check: {type: string, description: "Nushell run in the project with the card's changes applied; it exits non-zero when the acceptance criteria are not met"}
                contract: {type: string, description: "The developer that takes it, by name"}
            }), required: [title body size kind]}
        }
        handler: {|x, ctx|
            let developers = (plan-developers)
            if ($developers | is-empty) { return 'Not added: only a planning session adds cards.' }
            let title = ($x.title? | default '' | str replace -ra '\s+' ' ' | str trim)
            let contract = ($x.contract? | default '')
            if $title == '' or ($x.body? | default '' | str trim) == '' { return 'Not added: a card needs a title and a body.' }
            # a card with a contract that is not there would only fail when a worker takes it
            if $contract != '' and $contract not-in $developers { return $"Not added: no developer ($contract). They are ($developers | str join ', ')." }
            let same = (ai-board --dir (code-dir) | where {|c| $c.title == $title and $c.status != done } | get -o 0)
            if $same != null { return $"Not added: ($same.id) has that title already." }
            try {
                let c = (ai-board-add $title $x.body --dir (code-dir) --status proposed --by planner --size ($x.size? | default M) --kind ($x.kind? | default code)
                    --files ($x.files? | as-list) --after ($x.after? | as-list) --check ($x.check? | default '') --contract $contract)
                $"Added ($c.id), proposed."
            } catch {|e| $"Not added: ($e.msg). Correct that and call board_add again." }
        }
    }
    ai-config-env-tools board_hand_in {
        schema: {
            description: "Hand in your card for review, when the work is proposed and tried, or when you can get no further. The note is what the reviewer reads first."
            parameters: {type: object, properties: {
                done: {type: string, description: "What you did: the files proposed and the change in each"}
                measured: {type: string, description: "What you ran and what it showed, with its numbers; 'nothing' if nothing was run"}
                unfinished: {type: string, description: "What is missing, unsure or got worse; 'nothing' if all is done"}
            }, required: [done measured unfinished]}
        }
        # the card moves when the session ends: ai-work reads this note from the session's log and runs the card's check first
        handler: {|x, ctx|
            let empty = ([done measured unfinished] | where {|k| ($x | get -o $k | default '' | into string | str trim) == '' })
            if ($empty | is-not-empty) { return $"Not handed in: ($empty | str join ', ') is empty. Say it, or write 'nothing'." }
            let status = (try { (ai-board-card (own-card) --dir (code-dir)).status } catch {|e| return $"Not handed in: ($e.msg)" })
            if $status != doing { return $"Not handed in: your card is ($status). Answer in a sentence and stop." }
            $"Noted for ($env.AI_BOARD_CARD): it goes to review when you answer. Answer now, in a sentence or two."
        }
    }
}

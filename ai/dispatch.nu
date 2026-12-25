# What ai-work, ai-plan, ai-task and ai-code share about contracts: where a project keeps its own, which of them are
# developers, and the dispatcher, which picks the next card and who takes it.
use contract.nu [ai-ask-batch ai-contract-list ai-contract-load ai-contract-schema ai-contract-system ai-json]

# Where a project's contracts are: as given, else $env.AI_CONTRACTS, else <project>/contracts. ai.nu's own are found
# after them by contract.nu.
export def project-contracts [root: path, given?: string] {
    $given | default ($env.AI_CONTRACTS? | default ($root | path join contracts)) | path expand
}

# The contracts that take a card: {name, description}.
export def developers [contracts: path] {
    ai-contract-list --dir $contracts | where {|c| $c.verb == Enact and not $c.abstract } | select name description
}

# Ask the `dispatcher` contract. cards: a table {id, title, size, kind, round, summary}; developers: {name, description}.
# Returns {card, contract, reason, error}; card or contract is '' when the answer names none of those given.
export def ask-dispatcher [cards: table, developers: table, --contracts: path, --purpose: string, --tag: string = 'dispatch'] {
    # the server holds the answer to the names that are here
    let c = (ai-contract-load dispatcher --dir $contracts
        | upsert schema.fill.card.enum ($cards | get id) | upsert schema.fill.contract.enum ($developers | get name))
    let a = ([{system: (ai-contract-system $c), user: ({cards: $cards, developers: $developers} | to json -r), tag: $tag, schema: (ai-contract-schema $c)}]
        | ai-ask-batch --purpose $purpose --max-tokens 1500 | first)
    let r = ($a.content | ai-json)
    let known = {|v, names: list<string>| if $v in $names { $v } else { '' } }
    {card: (do $known $r.card? ($cards | get id)), contract: (do $known $r.contract? ($developers | get name)), reason: ($r.reason? | default ''), error: $a.error}
}

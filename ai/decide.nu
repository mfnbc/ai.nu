# Decisions by a System One model (2026-12-11): typed questions about a state, answered with calibrated probabilities
# and no prose. The API is Jev's (TypeSafe; `POST <baseurl>/systemone`: a state and questions of type noul, choice or
# score); CLM, the contrastive language model (github.com/Contrastive-LM/CLM), serves the same and adds
# `POST <baseurl>/rank` (a context, a question, answers ranked). Who answers is a purpose (default `decider`): its
# provider's baseurl (ending in /v1) and key, its model.
#
# Phrasing (CLM was trained on question -> answer pairs; Jev reads the same shape):
# - a question asks; its criteria are its ANSWERS (a noul's are a yes and a no, which the constructors require);
# - a state is prose: a record is sent as `key: value` lines, a list as `- item` lines, never JSON;
# - a choice's option labels are sent as neutral keys (o1, o2…) and mapped back, because a label's own words sway
#   the answer; only the answer texts are scored.
#
# Use: build the questions with ai-noul, ai-choice and ai-score, then `$states | ai-decide {id: question, …}`. A
# contract with verb Decide (ai-contract-decide) declares the questions and the thresholds in TOML.

use config.nu [ai-purpose-session]

# A yes/no question: the probability that the answer is yes. `yes` and `no` are the two answers, as sentences.
export def ai-noul [question: string, yes: string, no: string] {
    {type: noul, question: $question, yes: $yes, no: $no}
}

# A choice among answers: {label: answer text}; the label comes back, never sent.
export def ai-choice [question: string, answers: record] {
    {type: choice, question: $question, answers: $answers}
}

# An ordered scale: the answers from the lowest level to the highest; the expected level comes back.
export def ai-score [question: string, levels: list<string>] {
    {type: score, question: $question, levels: $levels}
}

# A state as prose: a string as it is, a record as `key: value` lines (a list value joined with '; '), a list as
# `- item` lines.
export def state-text [] {
    let s = $in
    match ($s | describe | str replace -r '<.*' '') {
        'string' => $s
        'record' => ($s | transpose k v | each {|x| let v = (if ($x.v | describe) =~ '^(list|table)' { $x.v | each {|i| $i | into string } | str join '; ' } else { $x.v | into string }); $"($x.k): ($v)" } | str join "\n")
        'list' | 'table' => ($s | each {|i| $"- ($i | into string)" } | str join "\n")
        _ => ($s | into string)
    }
}

# One question on the wire, and the map back from its neutral keys.
def wire [q: record] {
    match $q.type {
        'noul' => {q: {type: noul, instructions: $q.question, criteria: {true: $q.yes, false: $q.no}}, back: {}}
        'choice' => {
            let opts = ($q.answers | transpose label text | enumerate | each {|x| {key: $"o($x.index + 1)", label: $x.item.label, text: $x.item.text} })
            {q: {type: choice, instructions: $q.question, criteria: ($opts | reduce -f {} {|o, acc| $acc | insert $o.key $o.text })},
             back: ($opts | reduce -f {} {|o, acc| $acc | insert $o.key $o.label })}
        }
        'score' => {q: {type: score, instructions: $q.question, criteria: $q.levels}, back: {}}
        _ => (error make {msg: $"question type ($q.type): noul, choice or score"})
    }
}

def post [s: record, endpoint: string, body: record] {
    let r = (http post -e -f -t application/json -m ($env.AI_CONFIG?.request_timeout? | default 15min)
        --headers [Authorization $"Bearer ($s.api_key? | default '')"] $"($s.baseurl)/($endpoint)" $body)
    if $r.status != 200 {
        let why = (match $r.status { 401 => 'the key was refused', 422 => 'the request is malformed, or the model unknown', 502 => 'the server cannot reach its embedder', _ => '' })
        error make {msg: $"($endpoint) ($r.status) ($why): ($r.body | to json -r | str substring 0..300)"}
    }
    $r.body
}

# Typed questions about each state piped in (one state, or a list of them): per state, {id: answer}. A noul's answer is
# the probability of yes; a choice's {choice, confidence, probabilities} with the labels mapped back; a score's
# {score, legend, probabilities}.
export def ai-decide [
    questions: record            # {id: question}, built with ai-noul, ai-choice, ai-score
    --purpose(-u): string = 'decider'
    --temperature: float         # divides the logits (CLM: (0, 100], default 1)
] {
    let input = $in
    let many = (($input | describe) =~ '^(list|table)')
    let states = (if $many { $input } else { [$input] })
    let s = (ai-purpose-session $purpose)
    let wired = ($questions | transpose id q | each {|x| {id: $x.id} | merge (wire $x.q) })
    let qs = ($wired | reduce -f {} {|w, acc| $acc | insert $w.id $w.q })
    let answers = ($states | each {|st|
        let body = ({model: $s.model, state: ($st | state-text), questions: $qs} | if $temperature != null { insert temperature $temperature } else { $in })
        let a = (post $s systemone $body | get answers)
        $wired | reduce -f {} {|w, acc|
            let x = ($a | get $w.id)
            $acc | insert $w.id (match $w.q.type {
                'noul' => $x.noul
                'choice' => {choice: ($w.back | get $x.choice), confidence: $x.confidence,
                    probabilities: ($x.probabilities | transpose k p | reduce -f {} {|e, r| $r | insert ($w.back | get $e.k) $e.p })}
                _ => ($x | select -o score confidence legend probabilities)
            })
        }
    })
    if $many { $answers } else { $answers | first }
}

# Answers ranked for each context piped in (CLM's /rank): [{rank, candidate, prob}], best first.
export def ai-rank [
    question: string
    answers: list<string>
    --purpose(-u): string = 'decider'
] {
    let input = $in
    let many = (($input | describe) =~ '^(list|table)')
    let s = (ai-purpose-session $purpose)
    let out = ((if $many { $input } else { [$input] }) | each {|c| post $s rank {model: $s.model, context: ($c | state-text), question: $question, answers: $answers} | get ranked })
    if $many { $out } else { $out | first }
}

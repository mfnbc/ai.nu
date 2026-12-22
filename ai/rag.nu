# Retrieval (RAG) for ai.nu: batch embeddings by purpose, corpora of chunked text in a vector store, search by
# meaning. From nu-agent's RAG (github.com/mfnbc/nu-agent): Nushell does the I/O and the embedding calls, the
# ai_rag plugin (crates/nu_plugin_ai_rag) keeps the vectors in SQLite and scores them.
#
# A corpus lives in $nu.data-dir/ai-rag/: <name>.db (the vectors) and <name>.nuon (what built it: model, instruction,
# sources, when). Chunks are keyed by a hash of their text, so a rebuild embeds only what changed.
use config.nu [ai-purpose-session]

# The query instruction for e5-instruct style embedders (documents are embedded bare, queries with an instruction).
const QUERY_INSTRUCTION = 'Instruct: Given a question, retrieve passages that answer it'

export def ai-rag-dir [] { $nu.data-dir | path join ai-rag }

def need-plugin [] {
    if (which 'rag search' | is-empty) {
        error make {msg: "the ai_rag plugin is not registered: cargo build --release in crates/nu_plugin_ai_rag, then plugin add its target/release/nu_plugin_ai_rag"}
    }
}

# Embed many texts in batches by the `embedder` purpose (or --purpose): one vector per text, in order. A batch the
# server refuses is split in half and retried; a single text it refuses (longer than its context) is cut in half
# until it fits.
export def ai-embed-batch [
    --purpose(-u): string = 'embedder'
    --instruction: string = ''   # prefixed to every text (e5-instruct: 'Instruct: ...\nQuery: ')
    --batch: int = 32
] {
    let texts = $in
    let s = ai-purpose-session $purpose
    let prefix = if $instruction == '' { '' } else if ($instruction | str contains 'Query:') { $instruction } else { $"($instruction)\nQuery: " }
    $texts | chunks $batch | each {|b| embed-chunk $s ($b | each {|t| $"($prefix)($t)" }) } | flatten
}

def embed-chunk [s, texts: list<string>, --tries: int = 0] {
    let r = (http post -e -f -t application/json -m ($env.AI_CONFIG?.request_timeout? | default 15min)
        --headers [Authorization $"Bearer ($s.api_key? | default '')"]
        $"($s.baseurl)/embeddings" {model: $s.model, input: $texts, encoding_format: float})
    # no response at all: `http post --full` then returns a null status
    if $r.status == null { error make {msg: "the embedding server did not answer: the search is down, not the query at fault"} }
    if $r.status == 200 { return ($r.body.data | sort-by index | get embedding) }
    let why = ($r.body | to json -r | str substring 0..300)
    # a refusal for size is known by its message (llama.cpp sends it as a 500: "input (517 tokens) is too large")
    let too_large = ($why =~ '(?i)too large|exceeds|context (size|length)|too long')
    # any other server failure (a crashed device, an overloaded server) is retried, then reported; never a reason to
    # cut the text, which would store a vector of part of it under the whole text's key
    if $r.status >= 500 and not $too_large {
        if $tries < 3 { sleep (5sec * ($tries + 1)); return (embed-chunk $s $texts --tries ($tries + 1)) }
        error make {msg: $"embedding server failed \(HTTP ($r.status)\): ($why)"}
    }
    # a refusal: the batch, or a text, is larger than the server's context; split the batch, else cut the text
    if ($texts | length) > 1 {
        let h = (($texts | length) / 2 | math ceil)
        return ((embed-chunk $s ($texts | first $h)) | append (embed-chunk $s ($texts | skip $h)))
    }
    let t = ($texts | first)
    if ($t | str length) < 200 { error make {msg: $"embedding refused \(HTTP ($r.status)\): ($why)"} }
    embed-chunk $s [($t | str substring 0..<(($t | str length) / 2 | math floor))]
}

# Where a purpose's tokenizer is kept: passages are measured in the tokens of the model that embeds them.
export def tokenizer-path [purpose: string] { ai-rag-dir | path join tokenizers $"($purpose).json" }

# Fetch the tokenizer of the model a purpose embeds with, from its Hugging Face repository (the original model's, e.g.
# intfloat/multilingual-e5-large-instruct for a GGUF of it).
export def ai-rag-tokenizer [repo: string, --purpose(-u): string = 'embedder'] {
    let p = (tokenizer-path $purpose)
    mkdir ($p | path dirname)
    http get $"https://huggingface.co/($repo)/resolve/main/tokenizer.json" | to json -r | save -f $p
    {purpose: $purpose, repo: $repo, path: $p}
}

# Cut text into passages by characters, when no tokenizer is at hand (rag shred is the better cut): Markdown sections (by heading), then paragraphs packed up to --max-chars
# (a fence is kept whole where it fits). Each passage carries the heading path it sits under.
export def ai-rag-chunk [--max-chars: int = 1000, --title: string = ''] {
    let lines = ($in | lines)
    mut heads = []
    mut sections = []
    mut cur = []
    mut in_fence = false
    for l in $lines {
        if ($l | str starts-with '```') { $in_fence = not $in_fence }
        let h = if $in_fence { null } else { $l | parse -r '^(?<hashes>#{1,4})\s+(?<text>.+)$' | get -o 0 }
        if $h != null {
            if ($cur | is-not-empty) { $sections ++= [{heads: $heads, body: ($cur | str join "\n")}] }
            let level = ($h.hashes | str length)
            $heads = ($heads | first ([($level - 1) ($heads | length)] | math min)) | append ($h.text | str trim)
            $cur = []
        } else { $cur ++= [$l] }
    }
    if ($cur | is-not-empty) { $sections ++= [{heads: $heads, body: ($cur | str join "\n")}] }
    $sections | each {|sec|
        let path = ([$title] | append $sec.heads | where {|x| $x != '' } | str join ' › ')
        $sec.body | split row -r '\n\s*\n' | where {|p| ($p | str trim) != '' }
            | reduce -f [] {|p, acc|
                let last = ($acc | last | default '')
                if ($acc | is-not-empty) and (($last | str length) + ($p | str length) + 2) <= $max_chars {
                    $acc | drop | append $"($last)\n\n($p)"
                } else { $acc | append $p } }
            | each {|p| if ($p | str length) <= ($max_chars * 2) { [$p] } else {
                # an over-long paragraph (a long fence): by lines
                $p | lines | reduce -f [] {|l, acc| let last = ($acc | last | default '')
                    if ($acc | is-not-empty) and (($last | str length) + ($l | str length) + 1) <= $max_chars { $acc | drop | append $"($last)\n($l)" } else { $acc | append $l } } } }
            | flatten
            | each {|p| {title: $path, text: ($p | str trim)} }
    } | flatten | where {|c| ($c.text | str length) >= 40 }
}

# Build (or update) a corpus from records {source, title, text}: chunks keyed by their text, only new ones embedded,
# chunks no longer present removed. Returns {chunks, embedded, removed}.
export def ai-rag-build [
    name: string
    --purpose(-u): string = 'embedder'
    --max-tokens: int = 480    # per passage with its heading path, in the embedder's tokens (nu-agent's tuned size)
    --overlap: int = 50
    --batch: int = 32          # texts per embedding request (smaller keeps each GPU job short)
    --max-chars: int = 1000    # the size without a tokenizer
    --description: string = ''
] {
    need-plugin
    let docs = $in
    let dir = (ai-rag-dir)
    mkdir $dir
    let store = ($dir | path join $"($name).db")
    let tok = (tokenizer-path $purpose)
    if not ($tok | path exists) { print -e $"($name): no tokenizer for ($purpose) \(ai-rag-tokenizer\); passages sized by characters" }
    let chunks = ($docs | each {|d|
            let cut = if ($tok | path exists) { $d.text | rag shred --tokenizer $tok --max-tokens $max_tokens --overlap $overlap --title $d.title } else { $d.text | ai-rag-chunk --max-chars $max_chars --title $d.title }
            $cut | each {|c| $c | insert source $d.source } }
        | flatten | each {|c| $c | insert id ($"($c.source)\n($c.title)\n($c.text)" | hash sha256 | str substring 0..<24) } | uniq-by id)
    let have = if ($store | path exists) { open $store | query db 'select id from chunk' | get id } else { [] }
    let new = ($chunks | where {|c| $c.id not-in $have })
    let s = ai-purpose-session $purpose
    let meta = {name: $name, model: $s.model, purpose: $purpose, instruction: $QUERY_INSTRUCTION, description: $description,
                sources: ($chunks | get source | uniq | length), chunks: ($chunks | length)}
    # written first too, so a store being built can already be searched (complete: false until it is done)
    $meta | insert complete false | to nuon | save -f ($dir | path join $"($name).nuon")
    print -e $"($name): ($chunks | length) chunks, ($new | length) to embed by ($s.model)"
    let written = ($new | chunks 256 | enumerate | each {|b|
        let v = ($b.item | each {|c| $"($c.title)\n($c.text)" } | ai-embed-batch --purpose $purpose --batch $batch)
        let n = ($b.item | merge ($v | wrap embedding) | rag store --store $store)
        print -e $"  ($b.index * 256 + $n) / ($new | length)"
        $n } | append 0 | math sum)
    let removed = ($chunks | get id | rag prune --store $store)
    $meta | insert complete true | insert built (date now | format date '%+') | to nuon | save -f ($dir | path join $"($name).nuon")
    {chunks: ($chunks | length), embedded: $written, removed: $removed}
}

# The corpora built here, with what built them.
export def ai-rag-list [] {
    let dir = (ai-rag-dir)
    if not ($dir | path exists) { return [] }
    glob ($dir | path join '*.nuon') | each {|f| open $f }
}

# Delete a corpus: its <name>.db and <name>.nuon files in (ai-rag-dir). Returns the paths it removed.
export def ai-rag-drop [name: string] {
    let dir = (ai-rag-dir)
    let db = ($dir | path join $"($name).db")
    let meta = ($dir | path join $"($name).nuon")
    if not (($db | path exists) or ($meta | path exists)) {
        error make {msg: $"no corpus '($name)' in ($dir)"}
    }
    let removed = ([$db $meta] | where {|p| $p | path exists })
    rm ...$removed
    $removed
}

# Passages of a corpus nearest a question: {score, source, title, text}, best first. --source keeps only sources
# containing that text.
export def ai-rag-search [
    name: string
    query: string
    --k(-k): int = 5
    --source: string
] {
    need-plugin
    let dir = (ai-rag-dir)
    let meta = (open ($dir | path join $"($name).nuon"))
    let q = ([$query] | ai-embed-batch --purpose $meta.purpose --instruction $meta.instruction | first)
    if $source == null {
        rag search --store ($dir | path join $"($name).db") --query $q --k $k
    } else {
        rag search --store ($dir | path join $"($name).db") --query $q --k $k --source $source
    }
}

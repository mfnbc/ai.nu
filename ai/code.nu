# Nushell coding by a local model under review (from nu-agent's developer, github.com/mfnbc/nu-agent).
#
# ai-rag-nushell builds the `nushell` corpus the model searches: the installed Nushell's help for every command
# (exact for the version that runs the code) and the current documentation (book, cookbook, language guide, the
# release notes of the last two years). ai-code runs a contract (nu-developer by default) as a tool loop: the model
# reads the project, searches the documentation, checks its code with the parser, and proposes changes as
# <path>.proposed files. Nothing it does writes a project file. The session is saved; ai-code --resume answers it.
use base.nu [ai-req ai-call]
use config.nu [ai-purpose-session]
use contract.nu [ai-contract-load ai-contract-list ai-contract-ask ai-contract-decide ai-contract-system cmpl-contract]
use dispatch.nu [ask-dispatcher project-contracts]
use rag.nu [ai-rag-build ai-rag-search]
use data/tools/nushell.nu [nu-check]
use data/tools/godot.nu [gd-check]
use data/tools/scratch.nu [proposal-scratch]

const CONTRACTS = (path self data/contracts)
const DOCS_REPO = 'https://github.com/nushell/nushell.github.io.git'
# tools that only look things up: a run of turns using nothing else gets a note from the loop
const LOOKUP_TOOLS = [search_nu_docs search_godot_docs nu_help find_files read_file]
# turns without a proposal after which an Enact session's tools close until it proposes
const GATE_AFTER = 10
# a session's size (its request as JSON, in characters; about 3.5 to a token) past which older tool results are trimmed,
# under a 131,072-token context; the last tool results kept whole
const CONTEXT_CHARS = 330000
const KEEP_TOOL_RESULTS = 8
# the same error line this many times in a session is reported to the reviewer (recurring_errors)
const RECURRING = 3
# the closing request, when the turns are spent without an answer: sent with no tools, so the reply can only be words
const CLOSING = "The turns are spent and every tool is closed. Answer now, in words, from what you have seen in this session. Give the result asked for as far as you got, with its numbers; then what you proposed, if anything, and what its last check or run showed; then what is unfinished, untested or failing. Do not guess at what you did not see."
# an analysis session's rules, put before its task (--analysis)
const ANALYSIS = "This session is an analysis: the answer you write is the whole result. There are no propose tools and no file is wanted, so ignore the instructions about proposing. Work in run_nu (a longer script goes in its code), and answer as soon as you have what the task asks: the numbers, the examples, and what you could not establish."

# Build or update the `nushell` corpus. Only changed passages are embedded again, so it is cheap to rerun after a
# Nushell upgrade or a docs pull.
export def ai-rag-nushell [
    --purpose(-u): string = 'embedder'
    --since: string = ''   # release notes from this date (YYYY-MM-DD); default two years back
    --no-pull               # use the docs checkout as it is
    --batch: int = 32       # texts per embedding request
] {
    let repo = ($nu.cache-dir | path join ai-rag nushell.github.io)
    if not ($repo | path exists) {
        mkdir ($repo | path dirname)
        ^git clone -q --depth 1 $DOCS_REPO $repo
    } else if not $no_pull {
        do { cd $repo; ^git pull -q --ff-only } | complete | ignore
    }
    let since = if $since == '' { (date now) - 730day | format date '%Y-%m-%d' } else { $since }
    # the documentation, English only (the translations live in their own top-level directories)
    let docs = ([book cookbook lang-guide] | each {|d| glob ($repo | path join $d '**/*.md') } | flatten
        | each {|f| let rel = ($f | path relative-to $repo)
            {source: $"nushell.github.io/($rel)", title: (doc-title $f), text: (open --raw $f | strip-frontmatter)} })
    let notes = (glob ($repo | path join blog '*.md')
        | where {|f| let b = ($f | path basename); ($b =~ '^\d{4}-\d{2}-\d{2}-nushell_v?0_') and ($b | str substring 0..<10) >= $since }
        | each {|f| let b = ($f | path basename)
            {source: $"nushell.github.io/blog/($b)", title: $"Release notes ($b | parse -r 'nushell_v?(?<v>[\d_]+)' | get -o 0.v | default '' | str replace -a '_' '.')",
             text: (open --raw $f | strip-frontmatter)} })
    # the coding contract's standards' references (nushell-pro, nushell-style, nushell-usage)
    let standards = (standards-references nu-developer)
    let v = (version | get version)
    # every command this Nushell knows, its registered plugins' included
    let help = (help commands | get name | each {|c|
        try { {source: $"nu ($v) help: ($c)", title: $"help ($c)", text: (help ...($c | split row ' ') | ansi strip)} } catch { null } } | compact)
    print -e $"nushell corpus: ($docs | length) pages, ($notes | length) release notes since ($since), ($help | length) commands' help \(nu ($v)\), ($standards | length) standards' references"
    $docs | append $notes | append $help | append $standards
        | ai-rag-build nushell --purpose $purpose --batch $batch --description $"Nushell ($v): help for every installed command; the book, cookbook and language guide; release notes since ($since); the coding standards' references"
}

# Build or update the `nu-plugin` corpus for plugin work in Rust: the nu-plugin and nu-protocol sources (doc comments
# and signatures) at the installed Nushell's version, Nushell's example plugins at its tag, the book's and the
# contributor book's plugin chapters, and the plugin contract's standards' references.
export def ai-rag-nu-plugin [
    --purpose(-u): string = 'embedder'
    --batch: int = 32
] {
    let v = (version | get version)
    let reg = (glob ($nu.home-dir | path join .cargo registry src '*') | where {|d| ($d | path join $"nu-plugin-($v)" | path exists) } | get -o 0)
    if $reg == null { error make {msg: $"nu-plugin ($v) is not in the cargo registry: build any crate that depends on it first \(cargo fetch\)"} }
    # what a plugin author touches: nu-plugin whole; of nu-protocol the values, pipelines, signatures, types, errors
    let protocol = [value/**/*.rs pipeline/**/*.rs plugin/**/*.rs signature.rs syntax_shape.rs ty.rs example.rs span.rs errors/labeled_error.rs]
    let crates = (glob ($reg | path join $"nu-plugin-($v)" src '**/*.rs') | each {|f| {crate: $"nu-plugin-($v)", file: $f} }
        | append ($protocol | each {|g| glob ($reg | path join $"nu-protocol-($v)" src $g) } | flatten | each {|f| {crate: $"nu-protocol-($v)", file: $f} })
        | where {|c| not ($c.file | path basename | str starts-with 'test') }
        | each {|c| let rel = ($c.file | path relative-to ($reg | path join $c.crate))
            {source: $"($c.crate)/($rel)", title: $"($c.crate) › ($rel)", text: (open --raw $c.file)} })
    # Nushell's example plugins at the matching tag
    let ex = ($nu.cache-dir | path join ai-rag $"nushell-plugins-($v)")
    if not ($ex | path exists) {
        ^git clone -q --depth 1 --branch $v --filter=blob:none --sparse https://github.com/nushell/nushell.git $ex
    }
    if not ($ex | path join crates nu_plugin_example | path exists) {
        let r = (do { cd $ex; ^git sparse-checkout set crates/nu_plugin_example crates/nu_plugin_custom_values crates/nu_plugin_formats } | complete)
        if $r.exit_code != 0 { error make {msg: $"sparse checkout of the example plugins failed in ($ex): ($r.stderr | str trim)"} }
    }
    let examples = (glob ($ex | path join crates '**/*.rs') | each {|f| let rel = ($f | path relative-to $ex)
        {source: $"nushell@($v)/($rel)", title: $"example › ($rel)", text: (open --raw $f)} })
    let repo = ($nu.cache-dir | path join ai-rag nushell.github.io)
    let guides = ([book/plugins.md contributor-book/plugins.md contributor-book/plugin_protocol_reference.md]
        | each {|g| $repo | path join $g } | where {|f| $f | path exists }
        | each {|f| {source: $"nushell.github.io/($f | path relative-to $repo)", title: (doc-title $f), text: (open --raw $f | strip-frontmatter)} })
    let standards = (standards-references nu-plugin-developer)
    print -e $"nu-plugin corpus: ($crates | length) crate files, ($examples | length) example files, ($guides | length) guides, ($standards | length) standards' references \(nu ($v)\)"
    $crates | append $examples | append $guides | append $standards
        | ai-rag-build nu-plugin --purpose $purpose --batch $batch --description $"Nushell ($v) plugins: nu-plugin and nu-protocol source, the example plugins, the plugin guides, the standards' references"
}

# Build or update the `godot` corpus for GDScript work: the installed engine's own class reference (`godot --doctool`
# writes it, exact for the version that runs the code: every property, method, signal and constant with its types;
# this build carries no descriptions, so the guides carry the prose) and the GDScript guides of the Godot documentation (basics, static
# typing, style guide, warnings, exports). Classes the games here never touch (the editor's, XR, import formats, visual
# shader nodes) are left out, so the embedding stays cheap; --all keeps them.
export def ai-rag-godot [
    --purpose(-u): string = 'embedder'
    --batch: int = 32
    --all                  # every class, the editor's included
    --no-pull              # use the guides' checkout as it is
] {
    let v = (^godot --version | str trim)
    let tmp = ($nu.cache-dir | path join ai-rag godot-doctool)
    mkdir $tmp
    do { cd $tmp; ^godot --headless --doctool . } | complete | ignore
    let skip = '^(Editor|VisualShaderNode|XR|OpenXR|GLTF|FBX|Jolt|Android|WebXR|ResourceImporter|ENet|WebRTC|PacketPeer|Compositor|RenderingDevice|RD[A-Z]|Open[A-Z])'
    let classes = (glob ($tmp | path join doc classes '*.xml') | where {|f| $all or (($f | path parse | get stem) !~ $skip) }
        | each {|f| godot-class-doc $f })
    let repo = ($nu.cache-dir | path join ai-rag godot-docs)
    if not ($repo | path exists) {
        mkdir ($repo | path dirname)
        ^git clone -q --depth 1 --filter=blob:none --sparse https://github.com/godotengine/godot-docs.git $repo
        do { cd $repo; ^git sparse-checkout set tutorials/scripting/gdscript } | complete | ignore
    } else if not $no_pull {
        do { cd $repo; ^git pull -q --ff-only } | complete | ignore
    }
    let guides = (glob ($repo | path join tutorials scripting gdscript '*.rst') | each {|f| let rel = ($f | path relative-to $repo)
        {source: $"godot-docs/($rel)", title: $"gdscript › ($f | path parse | get stem)", text: (open --raw $f)} })
    print -e $"godot corpus: ($classes | length) classes \(($v)\), ($guides | length) GDScript guides"
    $classes | append $guides
        | ai-rag-build godot --purpose $purpose --batch $batch --description $"Godot ($v): the class reference \(godot --doctool\) and the GDScript guides"
}

# One class of the engine's reference (its doctool XML) as a passage: name, inheritance, description, then properties,
# methods, signals and constants with their one-line signatures and descriptions. The reference's markup is made plain.
def godot-class-doc [f: path] {
    let x = (open --raw $f | from xml)
    let kids = {|n: record, tag: string| $n.content? | default [] | where {|c| ($c.tag? | default '') == $tag } }
    let text = {|n: record| $n.content? | default [] | where {|c| ($c.tag? | default '') == '' } | get -o content | default [] | str join '' | str trim }
    let plain = {|t: string| $t | str replace -ra '\[/?(?:code|b|i|codeblock|gdscript|csharp|codeblocks|br|kbd|center)[^\]]*\]' ''
        | str replace -ra '\[(?:member|method|signal|constant|enum|param|class|annotation|theme_item|constructor|operator|url)\s+([^\]]+)\]' '$1' | str trim }
    let name = $x.attributes.name
    let params = {|m: record| do $kids $m param | each {|p| $"($p.attributes.name): ($p.attributes.type)" } | str join ', ' }
    let members = (do $kids (do $kids $x members | get -o 0 | default {content: []}) member
        | each {|m| $"- ($m.attributes.name): ($m.attributes.type)(if ($m.attributes.default? | default '') != '' { $' = ($m.attributes.default)' }) — (do $plain (do $text $m) | str replace -ra '\s+' ' ')" })
    let methods = (do $kids (do $kids $x methods | get -o 0 | default {content: []}) method
        | each {|m| let ret = (do $kids $m return | get -o 0.attributes.type | default 'void')
            let d = (do $kids $m description | get -o 0 | default {content: []} | do $text $in | do $plain $in | str replace -ra '\s+' ' ')
            $"- ($ret) ($m.attributes.name)\((do $params $m)\) — ($d)" })
    let signals = (do $kids (do $kids $x signals | get -o 0 | default {content: []}) signal
        | each {|m| $"- ($m.attributes.name)\((do $params $m)\) — (do $kids $m description | get -o 0 | default {content: []} | do $text $in | do $plain $in | str replace -ra '\s+' ' ')" })
    let consts = (do $kids (do $kids $x constants | get -o 0 | default {content: []}) constant
        | each {|m| $"- ($m.attributes.name) = ($m.attributes.value)" })
    let sec = {|h: string, rows: list| if ($rows | is-empty) { '' } else { $"\n## ($h)\n($rows | each {|l| $l | str replace -r ' — $' '' } | str join (char newline))\n" } }
    let desc = (do $kids $x description | get -o 0 | default {content: []} | do $text $in | do $plain $in)
    let brief = (do $kids $x brief_description | get -o 0 | default {content: []} | do $text $in | do $plain $in)
    {source: $"class:($name)", title: $name,
     text: $"# ($name)\nInherits: ($x.attributes.inherits? | default 'nothing')\n\n($brief)\n\n($desc)\n(do $sec 'Properties' $members)(do $sec 'Methods' $methods)(do $sec 'Signals' $signals)(do $sec 'Constants' $consts)"}
}

# The reference files of a contract's standards, as corpus sources under each repository's name.
def standards-references [contract: string] {
    ai-contract-load $contract --dir $CONTRACTS | get -o standards | default [] | each {|st|
        let d = (standard-checkout $st.repo)
        let name = ($d | path basename)
        $st.references? | default [$st.file] | each {|g| glob ($d | path join $g) } | flatten | uniq | each {|f| let rel = ($f | path relative-to $d)
            {source: $"($name)/($rel)", title: $"($name) › ($rel | path parse | get stem)", text: (open --raw $f | strip-frontmatter)} } } | flatten
}

def strip-frontmatter [] { $in | str replace -r '(?s)\A---\n.*?\n---\n' '' }
# A page's place (its directory); its own heading comes with each passage from the chunker. A page without a heading
# gets its file name.
def doc-title [f: string] {
    let dir = ($f | path dirname | path basename)
    if (open --raw $f | lines | any {|l| $l starts-with '# ' }) { $dir } else { $"($dir) › ($f | path parse | get stem)" }
}

# Standards (style guides kept by others, e.g. hustcer/nushell-craft's nushell-pro): checkouts in
# $nu.data-dir/ai-standards, followed as they are upstream.
export def ai-standards-dir [] { $nu.data-dir | path join ai-standards }

def standard-checkout [repo: string] {
    let d = (ai-standards-dir | path join ($repo | path basename | str replace -r '\.git$' ''))
    if not ($d | path exists) { mkdir (ai-standards-dir); ^git clone -q --depth 1 $repo $d }
    $d
}

# Pull every standard's checkout; returns each with its revision.
export def ai-standards-update [] {
    let d = (ai-standards-dir)
    if not ($d | path exists) { return [] }
    ls $d | where type == dir | get name | each {|r|
        do { cd $r; ^git pull -q --ff-only } | complete | ignore
        {name: ($r | path basename), revision: (do { cd $r; ^git rev-parse --short HEAD } | complete | get stdout | str trim)} }
}

# A standard's text for the instructions: the named `## ` sections of its file, with where it came from.
def standard-text [st: record] {
    let d = (standard-checkout $st.repo)
    let rev = (do { cd $d; ^git rev-parse --short HEAD } | complete | get stdout | str trim)
    let md = (open --raw ($d | path join $st.file))
    let want = ($st.sections? | default [])
    # a wanted name ending in * takes every section whose heading begins with the rest ("Agent Tip*")
    let parts = ($md | split row -r '(?m)^(?=## )' | where {|p|
        let h = ($p | lines | first | str replace '## ' '' | str trim)
        ($p | str starts-with '## ') and (($want | is-empty) or ($want | any {|w|
            if ($w | str ends-with '*') { $h | str starts-with ($w | str trim -r -c '*') } else { $h == $w } })) })
    let repo = ($st.repo | str replace -r '^https://github.com/' '')
    {name: $st.name, source: $"($repo)@($rev)", text: ($"# Standard: ($st.name) \(($repo) @ ($rev)\)\n\n" + ($parts | str join "\n"))}
}

# The line that names a failed result's error: what the shell or the tool said, without the place. Null when it did
# not fail.
def error-line [result: string] {
    let ls = ($result | lines | each {|l| $l | str trim })
    let head = ($ls | get -o 0 | default '')
    if ($head | str starts-with 'Error: ') { return $head }
    if $head !~ '^exit [1-9]' { return null }
    # an unknown command is only called an external failure; its help line has the name
    let unknown = ($ls | parse --regex '^help: (?<l>`.+` is neither a Nushell built-in)' | get -o 0.l)
    if $unknown != null { return $unknown }
    $ls | where {|l| $l =~ '^(x|×|error(\[\w+\])?:) ' } | get -o 0 | default $head
}

def log-dir [] { $nu.data-dir | path join ai-code }

# Ask a local model to write or change Nushell code, under a contract with tools (default nu-developer). Returns
# {answer, finished, proposals, turns, tools, recurring_errors, log}: proposals are the <path>.proposed files written in
# this session, for the reviewer to diff, apply (mv) or reject (rm). When the turns run out, one more is asked for with
# every tool closed: `finished` is then false and the answer is the model's account of what it has and what is missing.
# recurring_errors are the error lines met three times or more: often a broken environment, which the model works
# around rather than reports. --analysis is for a question whose answer is the result: no proposals, no gate.
# --resume <log> continues a session with the reviewer's answer as the task. With --steps, the task is the goal and the steps come one at a time: each is given when the last is answered,
# in the same session, with its own turn budget (the model works better on a step than on the whole at once).
export def ai-code [
    task: string
    --dir(-d): path              # the project (default: the current directory)
    --files(-f): list<string> = []   # files to put in front of the model at the start (relative to --dir)
    --purpose(-u): string = 'reasoner'
    --contract(-c): string = 'nu-developer'
    --contracts: string          # the project's contracts (default: $env.AI_CONTRACTS, else <project>/contracts); ai.nu's are found after them
    --steps(-s): list<string> = []   # the work in order, given one at a time (the task is then the goal)
    --max-turns: int             # per step; default: the contract's max_iterations
    --analysis                   # a question, not a change: the propose tools and the gate that asks for proposals are off
    --allow-run                  # let the model run Nushell snippets in the project (run_nu)
    --no-think                   # ask without the model's thinking (faster, weaker)
    --turn-tokens: int = 16000   # the most one turn may generate, thinking included (unbounded, a runaway think outlasted the request timeout)
    --try: string                # Nushell run in the scratch copy (the proposals applied) after every turn that proposes;
                                 # its output goes back to the model with the parse checks (needs --allow-run)
    --resume: path               # a saved session (its log) to continue
    --pending                    # also start from the proposals already waiting in the project (their paths are written to the session's list at the start); for a second round on the same change
    --start-from: list<string> = []   # as --pending, but only the proposals waiting for these paths
    --no-agents-md               # do not include the project's AGENTS.md in the system prompt
    --quiet(-q)
] {
    let root = ($dir | default (pwd) | path expand)
    let c = (ai-contract-load $contract --dir (project-contracts $root $contracts))
    if $c.action.verb not-in [Investigate Enact] { error make {msg: $"contract ($contract) is ($c.action.verb): ai-code runs Investigate and Enact"} }
    let enact = ($c.action.verb == 'Enact' and not $analysis)
    # the board's tools are offered only in its sessions: one that plans (ai-plan) or one that works on a card (ai-work)
    let board_tools = (if ($env.AI_BOARD_PLAN? | default '') != '' { [board_list board_card board_add] } else if ($env.AI_BOARD_CARD? | default '') != '' { [board_list board_card board_split board_hand_in] } else { [] })
    let tools = ($c.action.tools | where {|t| $enact or not ($t | str starts-with 'propose') }
        | where {|t| $allow_run or $t != 'run_nu' }
        | where {|t| $t in $board_tools or not ($t | str starts-with 'board_') })
    let s = (ai-purpose-session $purpose)
    let max = ($max_turns | default ($c.action.max_iterations? | default 20))
    let thinking = if $no_think { 1 } else { 2 }
    $env.AI_CODE_DIR = $root
    $env.AI_CODE_ALLOW_RUN = $allow_run
    $env.AI_CODE_CORPUS = ($c.action.corpus? | default 'nushell')
    let start = (date now)
    # this session's own scratch copy and proposal list (ai-code/sessions/<session>.txt): the copy lays over only the
    # listed proposals, so two sessions at once no longer see each other's; removed when the session ends
    let session = $"($start | format date '%Y%m%d-%H%M%S')-(random chars --length 4 | str lowercase)"
    $env.AI_CODE_SESSION = $session
    let session_list = ($nu.cache-dir | path join ai-code sessions $"($session).txt")
    if $pending or ($start_from | is-not-empty) {
        # a second round on the same change: the proposals already waiting in the project are this session's to start from
        cd $root
        let waiting = (glob '**/*.proposed' --exclude [**/target/** **/target-review/** **/.git/**]
            | each {|p| $p | path relative-to $root | str replace -r '\.proposed$' '' } | where {|p| $pending or $p in $start_from } | sort)
        mkdir ($session_list | path dirname)
        $waiting | str join (char newline) | save -f --raw $session_list
    }

    # the opening: the task, the project's place, the files asked for
    let shown = ($files | each {|f| let p = ($root | path join $f)
        if ($p | path exists) { $"### ($f)\n```\n(open --raw $p)\n```" } else { $"### ($f) \(does not exist yet\)" } } | str join "\n\n")
    # `sections = []`: the standard is only searched (the corpus has its references), nothing of it is in the prompt
    let standards = ($c.standards? | default [] | where {|st| $st.sections? != [] } | each {|st| standard-text $st })
    # AGENTS.md: the project's own conventions, read once per session and added after the contract's prompt and standards
    let agents_md_path = ($root | path join 'AGENTS.md')
    let agents_md_included = (not $no_agents_md) and ($agents_md_path | path exists)
    let agents_md_text = if $agents_md_included {
        let raw = (open --raw $agents_md_path | into string)
        let cap = 12000
        if ($raw | str length) > $cap {
            $"# This project \(AGENTS.md\)\n\n($raw | str substring 0..<$cap)\n\n[... AGENTS.md was cut at ($cap) characters]"
        } else {
            $"# This project \(AGENTS.md\)\n\n($raw)"
        }
    } else { null }
    let system = ([(ai-contract-system $c)] | append ($standards | get text) | append (if $agents_md_text != null { [$agents_md_text] } else { [] }) | str join "\n\n")
    let n = ($steps | length)
    let first = if $n == 0 { $"Task: ($task)" } else {
        $"Goal: ($task)\n\nThis is built a step at a time. Do only the current step: propose it, try it, and when it works answer briefly with what works and what you learned. The next step follows your answer.\n\nStep 1 of ($n): ($steps | first)" }
    let opening = ([$"Working directory: ($root)"] | append (if $analysis { [$ANALYSIS] } else { [] }) | append $first | append (if $shown != '' { [$"Files:\n\n($shown)"] } else { [] }) | str join "\n\n")
    # a tool that is named and not there would be missing without a word: 43 Godot sessions never compiled their code
    let absent = ($tools | where {|t| ($env.AI_TOOLS | get -o $t) == null })
    if ($absent | is-not-empty) { error make {msg: $"contract ($c.metadata.name): no tool ($absent | str join ', ')"} }
    # a search plugin built for another Nushell fails on every call, and the session goes on without its documentation
    if search_nu_docs in $tools {
        let fault = (try { ai-rag-search $env.AI_CODE_CORPUS "help" -k 1 | ignore; '' } catch {|e| $e.msg })
        if $fault =~ '(?i)(send|spawn) plugin' { error make {msg: "search_nu_docs does not work: the ai_rag plugin does not load. Rebuild it for this Nushell: cd crates/nu_plugin_ai_rag; cargo build --release; plugin add target/release/nu_plugin_ai_rag"} }
        if $fault != '' { print -e $"(ansi yellow)search_nu_docs does not work in this session: ($fault | lines | first)(ansi reset)" }
    }
    let fns = ($tools | each {|t| {type: function, function: ($env.AI_TOOLS | get $t | get schema | select name description parameters)} })
    let log = if $resume != null { $resume | path expand } else {
        mkdir (log-dir); (log-dir) | path join $"($start | format date '%Y%m%d-%H%M%S')-($task | str replace -ra '[^A-Za-z0-9]+' '-' | str substring 0..<40).nuon" }
    mut req = if $resume != null {
        let prev = (open $log)
        $prev.req | ai-req $s -r user (if $analysis { $"($ANALYSIS)\n\n($task)" } else { $task })
    } else {
        null | ai-req $s | ai-req $s -r system $system | ai-req $s -r user $opening
    } | upsert tools $fns | upsert tool_choice auto | upsert max_tokens $turn_tokens
    mut used = (if $resume != null { open $log | get -o tools | default [] } else { [] })
    mut answer = ''
    mut answers = []      # each step's answer
    mut turn = 0
    mut step = 0          # the current step (index into --steps)
    mut step_turn = 0     # turns in the current step
    mut lookups = 0       # consecutive turns that only looked things up
    mut unproposed = 0    # consecutive turns without a proposal (Enact)
    mut errors = []       # the error line of every failed call and --try
    # the contract may set its own gate (action.gate_after; 0 turns it off: a compiler in the loop keeps the work moving)
    let gate = ($c.action.gate_after? | default $GATE_AFTER)
    while $step_turn < $max {
        $turn += 1
        $step_turn += 1
        # an Enact session that goes too long without proposing is gated: the tools close but for proposing (and, before
        # the last two turns, reading and parse-checking) until it proposes. The server does not enforce the offered
        # list, so a call to a closed tool is refused below.
        let open = if not $enact { $tools } else if $step_turn >= $max - 1 { $tools | where {|t| $t | str starts-with 'propose' } } else if $gate > 0 and $unproposed >= $gate { $tools | where {|t| ($t | str starts-with 'propose') or $t in [read_file check_nu_syntax check_gd_syntax] } } else { $tools }
        # a card can always be handed in or split: the ways out when nothing can be proposed
        let open = ($open | append ($tools | where {|t| $t in [board_split board_hand_in] }) | uniq)
        $req = ($req | upsert tools ($fns | where {|f| $f.function.name in $open }))
        # a session past its context budget keeps the last tool results whole and the older ones to their first lines (a
        # file read whole fills a context; the model reads it again if it needs it)
        if ($req | to json -r | str length) > $CONTEXT_CHARS {
            let msgs = $req.messages
            let tool_ix = ($msgs | enumerate | where {|m| $m.item.role? == tool } | get index)
            let keep = ($tool_ix | last $KEEP_TOOL_RESULTS)
            $req = ($req | upsert messages ($msgs | enumerate | each {|m|
                if $m.item.role? == tool and $m.index not-in $keep and ($m.item.content | describe) == string and ($m.item.content | str length) > 600 {
                    $m.item | upsert content $"($m.item.content | str substring 0..<400)\n[... trimmed: an earlier result, read again if needed]" } else { $m.item } }))
            if not $quiet { print -e $"(ansi grey)[($turn)] context trimmed(ansi reset)" }
        }
        let r = ($req | ai-call $s --quiet --tag $"ai-code ($contract)" --thinking $thinking)
        # a turn that spent its tokens thinking and said nothing (no answer, no tool call) is no answer: ask it to act
        if ($r.tools? | is-empty) and (($r.content | default '') | str trim) == '' {
            $req = ($req | ai-req $s -r user "Your last turn ran out of room while thinking and produced nothing. Think less: take the next concrete step now, with a tool call.")
            if not $quiet { print -e $"(ansi grey)[($turn)] a turn that only thought: asked to act(ansi reset)" }
            continue
        }
        # a tool call written out as text (the chat template's markup in the answer) is no answer: send it back
        if ($r.tools? | is-empty) and (($r.content | default '') =~ '<tool_call>|<function=') {
            $req = ($req | ai-req $s -r assistant ($r.content | default '') | ai-req $s -r user "That tool call was written as text, so it was not made. Make it as a tool call.")
            if not $quiet { print -e $"(ansi grey)[($turn)] a tool call written as text: sent back(ansi reset)" }
            continue
        }
        if ($r.tools? | is-empty) {
            $answers ++= [($r.content | default '')]
            if $step + 1 >= $n { $answer = ($r.content | default ''); break }
            # the next step, in the same session
            $step += 1
            $req = ($req | ai-req $s -r assistant ($r.content | default '') | ai-req $s -r user $"Step ($step + 1) of ($n): ($steps | get $step)")
            $step_turn = 0
            $unproposed = 0
            $lookups = 0
            if not $quiet { print -e $"(ansi grey)── step ($step + 1) of ($n)(ansi reset)" }
            continue
        }
        $req = ($req | ai-req $s -r assistant ($r.content | default '') --tool-calls $r.tools)
        $lookups = if ($r.tools | all {|t| $t.function.name in $LOOKUP_TOOLS }) { $lookups + 1 } else { 0 }
        let last = ($r.tools | length) - 1
        for t in ($r.tools | enumerate) {
            let name = $t.item.function.name
            let args = (try { $t.item.function.arguments | from json } catch { $t.item.function.arguments })
            let before = ($used | where {|u| $u.tool == $name and $u.args == $args } | get -o 0)
            let result = if $name not-in $tools { $"Tool `($name)` is not available in this session." } else if $name not-in $open {
                $"Closed: `($name)` is closed until you propose \(($unproposed) turns without a proposal\). Open now: ($open | str join ', '). Propose your current version; the other tools reopen after it." } else {
                try { do ($env.AI_TOOLS | get $name | get handler) $args {} | into string } catch {|e| $"Error: ($e.msg)" } }
            if not $quiet { print -e $"(ansi grey)[($turn)] ($name) ($args | to nuon | str substring 0..<160)(ansi reset)" }
            $errors ++= [(error-line $result)]
            let md5 = ($result | hash md5)
            $used ++= [{turn: $turn, tool: $name, args: $args, result: ($result | str substring 0..<400), md5: $md5}]
            # notes from the loop, on the turn's last result: a repeated call, a run of lookups, the turn limit
            let notes = ([
                (if $before != null and $before.md5? == $md5 { $"You made this exact call at turn ($before.turn), and it returned exactly this." })
                (if $t.index == $last and $lookups >= 5 { $"($lookups) turns of lookups in a row. What the documentation has not settled by now, it will not: try it with run_nu if this session has it, otherwise write the code so that both outcomes are handled, and tell the reviewer.(if $enact { ' Then propose.' })" })
                (if $t.index == $last and $enact and $gate > 0 and $unproposed + 1 == $gate - 2 { $"($unproposed + 1) turns without a proposal; in two more, the tools close until you propose. Propose a complete first version and refine it by proposing again \(each proposal builds on the last\)." })
                (if $t.index == $last and $enact and $step_turn == $max - 2 { "Two turns are left, and from the next one only the propose tools remain. Propose what you have, and say what is unsure." })
                (if $t.index == $last and not $enact and $step_turn == $max - 2 { "Two turns are left; after them every tool closes and you answer from what you have. Get the one fact the answer most needs." })
            ] | compact)
            # an empty tool message is dropped by some servers (llama.cpp), leaving the assistant's tool calls unanswered:
            # the request then fails with "Cannot continue an assistant message that contains tool calls"
            let result = if ($result | str trim | is-empty) { "(the tool returned nothing)" } else { $result }
            let out = if ($notes | is-empty) { $result } else { $"($result)\n\n[Note from the loop: ($notes | str join ' ')]" }
            $req = ($req | ai-req $s -r tool $out --tool-call-id $t.item.id)
        }
        # after a turn that proposed, the loop checks for the model: each proposed .nu file parse-checked whole, and the
        # --try code run against the proposals; the results go back as facts, so a quick try is corrected by the tools
        let proposed = ($r.tools | where {|t| $t.function.name | str starts-with 'propose' } | each {|t| try { $t.function.arguments | from json | get path | str replace -r '(\.proposed)+$' '' } catch { null } } | compact | uniq)
        if ($proposed | is-not-empty) {
            # the scratch copy holds every proposal applied, so a file that uses another proposal's new export parses
            # against it (checked alone beside the real files, it reported a false "Export not found")
            let sc = (proposal-scratch $root run)
            let checks = ($proposed | where {|p| $p | str ends-with '.nu' } | each {|p| let f = ($sc.path | path join $p)
                if ($f | path exists) { $"Parse check of ($p): (nu-check (open --raw $f) --near $f)" } else { null } } | compact)
            # a GDScript file is compiled by the engine and linted, whole, in the same scratch copy
            let checks = ($checks | append ($proposed | where {|p| $p | str ends-with '.gd' } | each {|p| $"Check of ($p):\n(gd-check $p --root $root)" }))
            # registration: a command newly exported by a module of a package (a folder with mod.nu) is unreachable until
            # the package's mod.nu exports it; the model forgot this often enough that the loop says it, every time
            let exports_of = {|text: string| $text | parse --regex '(?m)^export def\s+(?:--\w+\s+)*["\x27]?(?<n>[^\s"\x27\[]+)' | get n }
            let checks = ($checks | append ($proposed | where {|p| ($p | str ends-with '.nu') and ($p | path basename) != 'mod.nu' } | each {|p|
                let f = ($sc.path | path join $p)
                let pkg = ($f | path dirname | path join mod.nu)
                if not (($f | path exists) and ($pkg | path exists)) { return null }
                let before = (let o = ($root | path join $p); if ($o | path exists) { do $exports_of (open --raw $o) } else { [] })
                let added = (do $exports_of (open --raw $f) | where {|n| $n not-in $before })
                let base = ($p | path basename)
                let listed = (open --raw $pkg | parse --regex '(?m)^\s*export use\s+\./(?<m>[\w.-]+)\s+(?<w>\[[^\]]*\]|\*)' | where m == $base
                    | each {|u| if $u.w == '*' { ['*'] } else { $u.w | str trim -c '[' | str trim -c ']' | split row -r '\s+' | where {|x| $x != '' } } } | flatten)
                let missing = (if '*' in $listed { [] } else { $added | where {|n| $n not-in $listed } })
                if ($missing | is-empty) { null } else {
                    $"Registration of ($p): ($missing | str join ', ') exported by ($base) but not by its package's mod.nu \(($pkg | path relative-to $sc.path)\); add them to an `export use ./($base) [...]` line there, unless they are meant only for sibling modules" }
            } | compact))
            let tried = (if $try == null or not $allow_run { [] } else {
                let t = (do { cd $sc.path; ^timeout 120 nu -c $try } | complete)
                if $t.exit_code != 0 { $errors ++= [(error-line $"exit ($t.exit_code)\n($t.stderr | ansi strip)")] }
                [$"Try \(($try | str substring 0..<120)\): exit ($t.exit_code)
($t.stdout | ansi strip | str substring 0..<2500)
($t.stderr | ansi strip | str substring 0..<1500)"] })
            let facts = ($checks | append $tried)
            if ($facts | is-not-empty) {
                $req = ($req | ai-req $s -r user $"[Automatic checks after your proposal]\n($facts | str join "\n\n")\nFix what failed with another proposal; when all pass, answer briefly.")
                if not $quiet { print -e $"(ansi grey)[($turn)] checks: ($facts | each {|f| $f | lines | first } | str join ' | ' | str substring 0..<200)(ansi reset)" }
            }
        }
        $unproposed = if ($r.tools | any {|t| $t.function.name | str starts-with 'propose' }) { 0 } else { $unproposed + 1 }
        {task: $task, steps: $steps, dir: $root, contract: $"($c.metadata.name) v($c.metadata.version)", lineage: $c.lineage, standards: ($standards | get source), model: $s.model, agents_md: $agents_md_included, req: $req, tools: $used} | to nuon | save -f $log
    }
    let finished = ($answer != '')
    if not $finished {
        # the budget is spent: one closing request without tools. A warning ahead of the end did not bring an answer (the
        # last turns went on proposing), so the tools are taken away instead.
        if not $quiet { print -e $"(ansi grey)── the turns are spent: closing answer(ansi reset)" }
        $req = ($req | reject -o tools tool_choice | ai-req $s -r user $CLOSING)
        let closing = (try { $req | ai-call $s --quiet --tag $"ai-code ($contract)" --thinking 1 | get -o content | default '' | str trim } catch {|e| print -e $"the closing request failed: ($e.msg)"; '' })
        let where = if $n > 0 { $" in step ($step + 1) of ($n)" } else { '' }
        $answer = if $closing == '' or $closing =~ '<tool_call>|<function=' { $"\(stopped($where) after ($max) turns without a final answer\)" } else {
            $"\(stopped($where) after ($max) turns; the closing answer, with every tool closed:\)\n\n($closing)" }
    }
    let recurring = ($errors | compact | uniq --count | where count >= $RECURRING | sort-by count --reverse | rename error count)
    if ($recurring | is-not-empty) and not $quiet { print -e $"(ansi yellow)recurring errors: ($recurring | each {|e| $'($e.count)x ($e.error)' } | str join ' | ')(ansi reset)" }
    let req_final = ($req | ai-req $s -r assistant $answer)
    {task: $task, steps: $steps, dir: $root, contract: $"($c.metadata.name) v($c.metadata.version)", lineage: $c.lineage, standards: ($standards | get source), model: $s.model, agents_md: $agents_md_included, finished: $finished, recurring_errors: $recurring, req: $req_final, tools: $used} | to nuon | save -f $log
    # the session's own proposals (its propose_* calls that were recorded)
    let proposals = ($used | where {|u| ($u.tool | str starts-with 'propose') and ($u.result | str starts-with 'Proposal recorded') }
        | get args.path | uniq | each {|p| {path: $p, proposed: $"($p).proposed", new: (not ($root | path join $p | path exists))} })
    let answer = if $n > 1 { $answers | enumerate | each {|a| $"Step ($a.index + 1): ($a.item)" } | append (if ($answers | length) < $n { [$answer] } else { [] }) | str join "\n\n" } else { $answer }
    # remove this session's list file and scratch copy (the comment above promised it)
    if ($session_list | path exists) { rm -f $session_list }
    if $session != '' {
        let ai_code_dir = ($nu.cache-dir | path join ai-code)
        let project_hash = ($root | hash sha256 | str substring 0..<10)
        let project_name = ($root | path basename)
        # the scratch copy lives under ai-code/<use>/<project>-<hash>/<session>; try both common kinds
        for kind in [run check] {
            let copy_base = ($ai_code_dir | path join $kind $"($project_name)-($project_hash)")
            let session_dir = ($copy_base | path join $session)
            if ($session_dir | path exists) {
                # the copy may contain symlinks to real data; rm -rf does not follow them, never delete through a link
                ^rm -rf -- $session_dir
            }
        }
    }
    {answer: $answer, finished: $finished, proposals: $proposals, turns: $turn, tools: ($used | get tool | uniq --count | each {|x| $"($x.value) ($x.count)" } | str join ', '), recurring_errors: $recurring, log: $log}
}

# The proposals in a project (the <path>.proposed files), each with its diff against the file.
export def ai-code-proposals [--dir(-d): path] {
    let root = ($dir | default (pwd) | path expand)
    cd $root
    glob '**/*.proposed' --exclude [**/.git/** **/target/**] | each {|p|
        let f = ($p | str replace -r '\.proposed$' '')
        let d = if ($f | path exists) { do { ^diff -u $f $p } | complete | get stdout } else { $"new file\n(open --raw $p)" }
        {path: ($f | path relative-to $root), diff: $d}
    }
}

# The saved ai-code sessions (the .nuon files in the log directory), newest first: one row per session. Older logs
# may lack fields (standards, and maybe others); a missing field is empty, not an error.
export def ai-code-log [
    --last(-n): int              # only the newest n sessions
    --dir(-d): path              # only sessions whose project (dir) is this path
] {
    let dir = if $dir != null { $dir | path expand }
    glob (log-dir | path join '*.nuon')
    | where {|f| ($f | path parse | get stem) =~ '^\d{8}-\d{6}' }
    | each {|f|
        let s = (open $f)
        if ($dir != null and ($s.dir? | default '') != $dir) { null } else {
            let tools = ($s.tools? | default [])
            let turns = ($tools | each {|t| $t.turn? } | compact)
            let calls = ($tools | each {|t| $t.tool? } | compact | uniq --count
                | reduce --fold {} {|it, acc| $acc | insert $it.value $it.count })
            let proposed = ($tools | where {|t| $t.tool? in ['propose_edit' 'propose_write'] }
                | each {|t| let a = ($t.args? | default null)
                    if ($a | describe) =~ '^record' { $a.path? } else { null } }
                | compact | uniq)
            {when: ($f | path parse | get stem | str substring 0..<15 | into datetime --format '%Y%m%d-%H%M%S'),
             task: ($s.task? | default '' | str substring 0..<80),
             contract: ($s.contract? | default ''),
             model: ($s.model? | default ''),
             turns: (if ($turns | is-empty) { 0 } else { $turns | math max }),
             calls: $calls,
             proposed: $proposed,
             log: $f}
        } }
    | compact
    | sort-by when --reverse
    | if $last != null { first $last } else { }
}

# The saved ai-code sessions, counted per contract version: one row per contract, with how many sessions ran it, the
# mean turns per session (1 decimal), and how many of its sessions proposed at least one path. --since keeps only the
# sessions from the last that long.
export def ai-code-stats [
    --since: duration            # only sessions whose `when` is within that duration of now
] {
    let cutoff = if $since != null { (date now) - $since } else { null }
    ai-code-log
    | where {|s| $cutoff == null or $s.when >= $cutoff }
    | group-by --to-table contract
    | each {|g| {contract: $g.contract,
                 sessions: ($g.items | length),
                 turns: ($g.items | get turns | math avg | math round --precision 1),
                 proposed: ($g.items | where {|s| not ($s.proposed | is-empty) } | length)} }
    | sort-by contract
}

# A task to the contract that fits it, the front door to ai.nu's contracts. Name the contract (-c), or let the finder
# choose among those that can take this input: piped records go to an Enrich contract (one answer per record), a task
# in words to an Investigate or Enact contract (a tool loop, ai-code). The choice is constrained to the contracts'
# names, or none, with a reason, and printed before it runs; --pick only shows it. The project's contracts are found
# first (--dir, $env.AI_CONTRACTS or <project>/contracts), then ai.nu's own. The planner and the dispatcher are not among
# them: they work on the board (ai-plan, ai-work --choose).
export def ai-task [
    task: string = ''
    --contract(-c): string@cmpl-contract
    --dir: string                # where the project's contracts are
    --pick                       # only show which contract would take it, and why
    --purpose(-u): string = 'reasoner'   # who does the task (the contract's work)
    --picker: string = 'finder'          # who chooses the contract
    --project(-d): path          # the project an Investigate/Enact task works in (default: the current directory)
    --files(-f): list<string> = []
    --steps(-s): list<string> = []   # for ai-code: the work in order, one step at a time
    --allow-run
    --max-turns: int
    --max-tokens: int = 600      # per answer, for Enrich
] {
    let records = $in
    let piped = ($records != null)
    if not $piped and $task == '' { error make {msg: "a task in words, or records piped in"} }
    let dir = (project-contracts ($project | default (pwd)) $dir)
    # an abstract contract is only extended, never asked: it is not among those that can take this input
    let eligible = (ai-contract-list --dir $dir
        | where name not-in [planner dispatcher]
        | where {|c| not $c.abstract and if $piped { $c.verb in [Enrich Decide] } else { $c.verb in [Investigate Enact] } })
    if ($eligible | is-empty) { error make {msg: $"no contract here takes (if $piped { 'records' } else { 'a task in words' })"} }
    let chosen = if $contract != null {
        let c = ($eligible | where name == $contract | get -o 0)
        if $c == null { error make {msg: $"contract ($contract) is not here, or cannot take (if $piped { 'records' } else { 'a task in words' }): ($eligible | get name | str join ', ')"} }
        $c | insert reason 'named'
    } else {
        # the task as the one card; `none` is a developer like the others, so the answer may name it
        let summary = (if $piped { $"Records like this one:\n($records | first | to json -r | str substring 0..<1500)\nTask: ($task)" } else { $task })
        let card = {id: task, title: ($task | lines | get -o 0 | default 'records'), size: '', kind: '', round: 1, summary: $summary}
        let devs = ($eligible | each {|c| {name: $c.name, description: $"($c.description) \(($c.verb), ($c.domain)\)"} } | append {name: none, description: 'when none of the others fits the task'})
        let r = (ask-dispatcher [$card] $devs --contracts $dir --purpose $picker --tag 'ai-task pick')
        if $r.contract in ['' none] { error make {msg: $"no contract fits \(($r.reason | default -e $r.error)\). Here: ($eligible | get name | str join ', ')"} }
        $eligible | where name == $r.contract | first | insert reason $r.reason
    }
    print -e $"(ansi grey)contract: ($chosen.name) \(($chosen.verb), from ($chosen.from)\): ($chosen.reason)(ansi reset)"
    if $pick { return ($chosen | select name verb from reason) }
    if $chosen.verb == 'Decide' {
        $records | ai-contract-decide $chosen.path --dir $dir
    } else if $chosen.verb == 'Enrich' {
        $records | ai-contract-ask $chosen.path --dir $dir --purpose $purpose --max-tokens $max_tokens
    } else {
        (ai-code $task --contract $chosen.path --contracts $dir --dir $project --files $files --steps $steps --purpose $purpose --max-turns $max_turns --allow-run=$allow_run)
    }
}

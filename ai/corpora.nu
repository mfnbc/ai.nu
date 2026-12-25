# The documentation a session searches, and how each corpus is built: Nushell and its help (ai-rag-nushell), the plugin
# crates (ai-rag-nu-plugin), Godot (ai-rag-godot), and the standards that contracts name (ai-standards-update).
use rag.nu [ai-rag-build]
use contract.nu [ai-contract-load]

const CONTRACTS = (path self data/contracts)

const DOCS_REPO = 'https://github.com/nushell/nushell.github.io.git'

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

export def standard-checkout [repo: string] {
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

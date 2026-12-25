# Tools for writing Nushell (ported from nu-agent, github.com/mfnbc/nu-agent): documentation by meaning (the `nushell`
# corpus, ai-rag-nushell), the installed Nushell's own help, a parse check, the working directory read-only, and
# changes as proposals (`<path>.proposed`, never the file itself). Used by ai-code (ai/code.nu).
#
# The working directory is $env.AI_CODE_DIR (ai-code sets it; else the current directory); files outside it are
# refused. run_nu runs code only when $env.AI_CODE_ALLOW_RUN is true.
use ../../config.nu *
use ../../rag.nu [ai-rag-search]
use scratch.nu [proposal-scratch session-proposals]

def code-dir [] { $env.AI_CODE_DIR? | default (pwd) | path expand }

# A path inside the working directory, absolute; null if it escapes.
def inside [p: string] {
    let root = (code-dir)
    let a = (if ($p | str starts-with '/') { $p } else { $root | path join $p }) | path expand -n
    if $a == $root or ($a | str starts-with $"($root)/") { $a } else { null }
}

# Parse errors whose message does not say what to write although the cause is mechanical (chosen from the first errors
# of 558 failed checks, 2026-12-22): where the message and the line it quotes both match, the fix goes with it.
const PARSE_FIXES = [
    [message line fix];
    ['expected arrow|expected colon' 'def .*\]\s*(:|->)' 'a result type is written with its input type: `def f [s: string]: nothing -> bool {`']
    ['Extra tokens' '^let mut ' 'a mutable variable is `mut x = ...`, not `let mut`']
    ['Missing required positional' '\{ *[a-z][\w-]* *\}' 'a closure passes the item on itself: `each {|x| my-command $x }`']
    ['expected \.\.' '\$\w+\?' '`$x?` is not syntax: `?` marks a step of a cell path (`$x.field?`)']
    ['Incomplete math|expected block, closure or record' '\b(and|or)$' 'a condition over several lines goes in parentheses, whole: `if ($a and`, then `$b) {`']
    ["Types 'nothing' and .* not compatible for the '='" '=' 'a variable that starts as null is declared `mut x: any = null`']
    ['Extra positional' '\bstr pad-?(left|right)?\b' 'pad with `fill -a r -c "0" -w 4`']
    ['Invalid literal' '\\[\[\]]' 'a bracket needs no escape in "..."; a regex goes in single quotes']
]

# Mistakes that parse and then fail or give a wrong result, seen in review. Only what is wrong wherever it stands: a
# rule that would flag correct code stays a lesson of the contract. `pattern` is matched against one line at a time,
# with comments and the contents of strings blanked (blank-text).
const LINT = [
    [name pattern message];
    [list-pipeline '\[\s*\$[\w.?-]+\s*\|' 'a pipeline inside a list literal needs parentheses: `[($x | get a)]`; bare, each word is an item']
    [list-operator '\[\s*(?:\([^()\[\]]*(?:\([^()]*\)[^()\[\]]*)*\)|\$[\w.?-]+)\s*(?:\+|\+\+)\s' 'an operator inside a list literal needs parentheses: `[($a + $b)]`; bare, `+` is an item']
    [range-minus-one '(?<![\w.)])0\.\.\((?:\$[\w.?-]+|\(\$[\w.?-]+ \| length\)) - 1\)' 'counts down to -1 when the size is 0: write `0..<$n`']
    [str-case '\bstr (?:down|up)case\b' 'deprecated: `str lowercase`, `str uppercase`']
    [has-command '\|\s*has\s' '`has` is an operator between two values: `$list has $x`']
    [uniq-by-closure '\buniq-by\s+\{' '`uniq-by` takes column names: add the key as a column first']
    [path-self '^(?!.*\bconst\b).*\bpath self\b' '`path self` runs only at parse time: `const HERE = (path self x)` at module level, then $HERE']
    [number-hex '\binto string\b[^|;]*\s--(?:hex|radix)\b' 'a number in hex: `1604 | format number | get upperhex` is 0x644; a letter from its code point: `char --integer 0x644`']
    [msgpack-twice '\bto msgpackz?\b[^|]*\|\s*save\b(?!.*\s(?:--raw|-\w*r))' '`save` encodes by the extension: pipe the data itself into `save x.msgpackz`']
]

# The file that `use <m>` reads from the directory `d`: the file named, or a package's mod.nu; '' when there is none.
def module-file [d: string, m: string] {
    let f = ($d | path join ($m | str trim -c '"' | str trim -c "'"))
    [$f $"($f).nu" ($f | path join mod.nu)] | where {|p| ($p | path exists) and ($p | path type) == file } | get -o 0 | default ''
}

# The names in a `use` list (`[a b]`).
def use-list [what: string] {
    $what | str trim -c '[' | str trim -c ']' | split row -r '[\s,]+' | where {|x| $x != '' } | each {|x| $x | str trim -c '"' }
}

# The letters of the Arabic block (U+0600..U+06FF) that stand in `new` and nowhere in `old`: a Hebrew letter sent as
# its Arabic look-alike (lamed U+05DC as U+0644, vav U+05D5 as U+0648) compiles and never matches, so the proposal tools
# refuse it. The range is the regex class \x{0600}-\x{06FF}, never the letters themselves. A file that already holds
# such letters (Arabic data) passes them on: they stand in `old` too.
export def stray-letters [old: string, new: string]: nothing -> list<string> {
    let new_letters = ($new | parse --regex '(?<c>[\x{0600}-\x{06FF}])' | get c | uniq)
    let old_letters = ($old | parse --regex '(?<c>[\x{0600}-\x{06FF}])' | get c)
    $new_letters | where {|c| $c not-in $old_letters }
}

# The refusal for stray letters: names each letter's code point (U+0644) and says a Hebrew letter was probably meant.
def stray-refusal [stray: list<string>] {
    let named = (0x600..0x6FF | where {|i| (char --integer $i) in $stray } | each {|i| $i | format number | get upperhex | str replace '0x' 'U+0' } | str join ', ')
    $"Refused: ($named) \(an Arabic letter, U+0600..U+06FF\) stands in the text and nowhere in the file. A Hebrew letter was probably meant \(lamed U+05DC, vav U+05D5\); an Arabic look-alike compiles and never matches. Nothing was saved."
}

# The commands a module file makes available: those it exports, and those it re-exports from other files.
def module-exports [f: string, --depth: int = 4] {
    if $f == '' or $depth == 0 { return [] }
    let text = (open --raw $f)
    let own = ($text | parse --regex '(?m)^\s*export\s+def\s+(?:--\w+\s+)*[\x27"]?(?<n>[^\s"\x27\[]+)' | get n)
    $text | parse --regex '(?m)^\s*export\s+use\s+(?<m>\S+)\s+(?<what>\[[^\]]*\]|\*)' | each {|u|
        if $u.what == '*' { module-exports (module-file ($f | path dirname) $u.m) --depth ($depth - 1) } else { use-list $u.what }
    } | flatten | append $own | uniq
}

# Where the project defines a command: "defined in <file>, ..." with how to reach it, or null when it does not. A model
# that calls a command its package does not export reads only that the name is unknown.
def where-defined [name: string, root: string] {
    let pat = $"^\\s*\(export\\s+)?def\\s+\(--\\w+\\s+)*[\"']?($name | str replace -ra '([^\w -])' '\$1')[\"']?\\s*\\["
    let hits = (do { cd $root; ^grep -rnE --include=*.nu --exclude-dir=target --exclude-dir=.git --exclude-dir=scratch $pat . } | complete | get stdout | lines)
    if ($hits | is-empty) { return null }
    let h = ($hits | first | parse --regex '^\./(?<file>[^:]+):(?<line>\d+):(?<text>.*)$' | first)
    if ($h.text =~ '^\s*export') {
        # the package that brings it: the outermost directory above the file whose mod.nu makes the name available
        let above = ($h.file | path dirname | path split)
        let pkg = (1..<(($above | length) + 1) | each {|i| $above | first $i | path join }
            | where {|p| $name in (module-exports (module-file $root $p)) } | get -o 0)
        $"`($name)` is defined in ($h.file):($h.line); load it with " + (if $pkg != null { $"`use ($pkg) *`" } else { $"`use ($h.file) ($name)` \(no mod.nu exports it\)" })
    } else { $"`($name)` is defined in ($h.file):($h.line) but not exported: only that file can call it" }
}

# The parser's diagnostics as "line N: message" with the line quoted, plus the names that would run as external
# programs although no such program exists (an invented command parses as an external call, so the parser alone
# misses it). "OK" when both are clean.
# The parser's verdict on `code` (checked as a file of its own). With --near (the file it belongs to), it is checked in
# that file's directory, so its `use` paths resolve, and the commands that file (or its proposal) defines count as known.
# What the lint table finds follows the verdict as notes.
export def nu-check [code: string, --near: string] {
    let dir = if $near != null and ($near | path dirname | path exists) { $near | path dirname } else { $nu.temp-dir? | default '/tmp' }
    let defs_in = {|text: string| $text | parse --regex '(?m)^\s*(?:export\s+)?def\s+(?:--\w+\s+)*[\x27"]?([^\s\x27"\[]+)' | get capture0 }
    # a snippet that belongs to no file runs from the project's root (run_nu), so its `use` paths resolve from there
    let base = if $near == null { code-dir } else { $near | path dirname }
    let defined = (do {
        let texts = (if $near == null { [$code] } else { [$near $"($near).proposed"] | where {|f| $f | path exists } | each {|f| open --raw $f } })
        # the commands the file imports: `use ./m.nu [a b]` and `use ./m.nu name` name them, `use ./m.nu *` takes every
        # def of m.nu, and `use package *` what its mod.nu makes available
        let uses = ($texts | each {|t| $t | parse --regex '(?m)(?:^|;)\s*(?:export\s+)?use\s+(?<m>[^\s;]+)\s+(?<what>\[[^\]]*\]|\*|[^\s;]+)' } | flatten)
        let imported = ($uses | each {|u|
            if ($u.what | str starts-with '[') { use-list $u.what } else {
                let f = (module-file $base $u.m)
                if $f == '' { [] } else if ($f | path basename) == mod.nu { module-exports $f } else { do $defs_in (open --raw $f) }
            }
        } | flatten)
        # a module of a package also sees what the package's mod.nu imported before it (a sibling module's commands
        # called in a closure resolve that way), so every name mod.nu imports counts as known
        let package = ($base | path join mod.nu)
        let siblings = (if $near != null and ($package | path exists) and ($near | path basename) != mod.nu {
            open --raw $package | parse --regex '(?m)^\s*(?:export\s+)?use\s+\S+\s+(?<what>\[[^\]]*\])' | get what | each {|w| use-list $w } | flatten
        } else { [] })
        $texts | each {|t| do $defs_in $t } | flatten | append $imported | append $siblings | uniq })
    let f = (mktemp --tmpdir-path $dir --suffix .nu .ai-code-check-XXXXXXXX)
    $code | save -f --raw $f
    let lib = (if $near == null { [-I $base] } else { [] })
    let r = (do { ^nu --no-config-file ...$lib --ide-check 50 $f } | complete)
    rm -f $f
    let bytes = ($code | encode utf8)
    let lines = ($code | lines)
    let found = ($r.stdout | lines | each {|l| try { $l | from json } catch { null } } | compact
        | where {|d| $d.type? == 'diagnostic' } | select severity message span | uniq)
    # spans past the end of the code are in the modules it imports: counted, not attributed to a line of it
    let elsewhere = ($found | where {|d| $d.span.start >= ($code | encode utf8 | bytes length) } | length)
    let diags = ($found | where {|d| $d.span.start < ($code | encode utf8 | bytes length) }
        | each {|d|
            let n = ($bytes | bytes at 0..<([$d.span.start ($bytes | length)] | math min) | decode utf-8 | $"($in)|" | lines | length)
            let line = ($lines | get -o ($n - 1) | default '' | str trim)
            let fix = ($PARSE_FIXES | where {|p| $d.message =~ $p.message and $line =~ $p.line } | get -o 0.fix)
            $"line ($n): ($d.severity): ($d.message)\n    ($line)(if $fix != null { $"\n    fix: ($fix)" })" })
    let unknown = (try { ast --flatten $code } catch { [] } | where shape == shape_external | get content | uniq
        | where {|c| not ($c | str starts-with '^') and $c not-in $defined and (which $c | is-empty) })
        | each {|c| $"`($c)` is not a Nushell command \(it would run as an external program, and none is installed\)" }
    let all = ($diags | append $unknown)
    let note = if $elsewhere > 0 { [$"\(($elsewhere) problem\(s\) inside the modules this code imports, not in it\)"] } else { [] }
    let verdict = if ($all | is-empty) { ['OK'] | append $note | str join ' ' } else { $all | append $note | str join "\n" }
    # the lint's findings are notes beside the verdict, not part of it: the code parses
    let lint = (nu-lint $code | each {|h| $"note: line ($h.line): ($h.message)\n    ($lines | get ($h.line - 1) | str trim)" })
    if ($lint | is-empty) { $verdict } else { [$verdict "Notes (correct those in lines you wrote):"] | append $lint | str join "\n" }
}

# The code with its comments and the contents of its strings blanked, line for line.
def blank-text []: string -> string {
    $in | str replace -ar '(?s)r#+\x27.*?\x27#+|"(?:\\.|[^"\\])*"|\x27[^\x27]*\x27|`[^`\n]*`|(?m:(?<=^|\s)#[^\n]*)' {|| $in | str replace -ar '[^\n]' '_' }
}

# The lint table's findings in `code`: {line, name, message}, by line.
export def nu-lint [code: string]: nothing -> table {
    $code | blank-text | lines | enumerate | each {|l|
        $LINT | where {|r| $l.item =~ $r.pattern } | each {|r| {line: ($l.index + 1), name: $r.name, message: $r.message} }
    } | flatten
}

def ok-path [p: string] { let a = (inside $p); if $a == null { error make {msg: $"($p) is outside the working directory"} }; $a }

# Record a proposal in the session's list file ($nu.cache-dir/ai-code/sessions/<session>.txt, one project-relative
# path per line, no duplicates), so the scratch copy lays over exactly this session's proposals. With no
# AI_CODE_SESSION there is no list: the copy takes every <path>.proposed in the project.
def session-note [rel: string] {
    let session = ($env.AI_CODE_SESSION? | default '')
    if $session == '' { return }
    let dir = ($nu.cache-dir | path join ai-code sessions)
    mkdir $dir
    let list = ($dir | path join $"($session).txt")
    let lines = (if ($list | path exists) { open --raw $list | lines } else { [] })
    if $rel not-in $lines { $lines | append $rel | str join (char newline) | save -f --raw $list }
}

export-env {
    ai-config-env-tools search_nu_docs {
        schema: {
            description: "Search this session's documentation by meaning. For Nushell work: the book, cookbook, language guide, recent release notes, every installed command's help, and the coding standards. For plugin work: the nu-plugin and nu-protocol source with its doc comments, Nushell's example plugins, the plugin guides. Use it before writing any command, flag, type or method you are not certain of: these change between releases and your memory of them may be out of date."
            parameters: {type: object, properties: {
                query: {type: string, description: "What you want to do or know, in plain words (e.g. 'parse a CSV string into a table', 'optional cell path access')"}
                k: {type: integer, description: "How many passages (default 5)"}
                source: {type: string, description: "(Optional) only passages whose source contains this, e.g. 'nushell-craft' (the coding standard), 'help:' (command help), 'book', 'blog' (release notes)"}
            }, required: [query]}
        }
        handler: {|x, ctx|
            ai-rag-search ($env.AI_CODE_CORPUS? | default nushell) $x.query -k ($x.k? | default 5) --source ($x.source? | default null)
                | each {|h| $"## ($h.title)  \(($h.source), score ($h.score | math round -p 3)\)\n($h.text)" } | str join "\n\n---\n\n"
        }
    }
    ai-config-env-tools nu_help {
        schema: {
            description: "The installed Nushell's own help for one command: its signature, flags, input/output types and examples. Exact for the version that will run the code. If the name is not a command, the commands whose names or descriptions match it."
            parameters: {type: object, properties: {command: {type: string, description: "The command, e.g. 'str replace' or 'http post'"}}, required: [command]}
        }
        handler: {|x, ctx|
            let c = ($x.command | str trim)
            let h = (try { help ...($c | split row ' ') | ansi strip } catch { '' })
            if ($h | str trim) != '' and $c in (help commands | get name) { $h | str substring 0..<6000 } else {
                # by name or description, else the commands sharing the first word (`str trimm` -> the str commands)
                let found = (help commands | where {|h| ($h.name | str contains $c) or ($h.description | str lowercase | str contains ($c | str lowercase)) }
                    | if ($in | is-empty) { help commands | where {|h| ($h.name | split row ' ' | first) == ($c | split row ' ' | first) } } else { $in } | first 15)
                let here = (where-defined $c (code-dir))
                if $here != null { $"Not a built-in command, but this project's: ($here). Its help: that `use`, then `help ($c)`, in run_nu." } else if ($found | is-empty) { $"No command `($c)`, and none matching it." } else {
                    $"No command `($c)`. Matching commands:\n" + ($found | each {|h| $"- ($h.name): ($h.description)" } | str join "\n") }
            }
        }
    }
    ai-config-env-tools check_nu_syntax {
        schema: {
            description: "Parse-check Nushell code with the installed Nushell: syntax errors, unknown flags, type errors the parser sees, and command names that do not exist. Returns OK, or each problem with its line. Pass the code you drafted (a whole new file, or the changed block); give `path` when the code belongs to a file, so its `use` paths resolve."
            parameters: {type: object, properties: {
                code: {type: string, description: "The Nushell code"}
                path: {type: string, description: "(Optional) the file the code belongs to, relative to the working directory"}
            }, required: [code]}
        }
        handler: {|x, ctx|
            let near = if ($x.path? | default '') != '' { inside $x.path } else { null }
            nu-check $x.code --near $near
        }
    }
    ai-config-env-tools find_files {
        schema: {
            description: "Find files in the working directory by a glob pattern (e.g. '**/*.nu'). Prefer narrow patterns; at most 100 paths are returned."
            parameters: {type: object, properties: {pattern: {type: string, description: "A glob relative to the working directory"}}, required: [pattern]}
        }
        handler: {|x, ctx|
            let root = (code-dir)
            let hits = (cd $root; try { glob $x.pattern --exclude [**/.git/** **/target/** **/node_modules/**] } catch { [] })
                | where {|p| (inside $p) != null } | each {|p| $p | path relative-to $root } | sort
            if ($hits | is-empty) { '(no matches)' } else if ($hits | length) > 100 {
                ($hits | first 100 | str join "\n") + $"\n… and ($hits | length | $in - 100) more: narrow the pattern" } else { $hits | str join "\n" }
        }
    }
    ai-config-env-tools read_file {
        schema: {
            description: "Read a text file in the working directory, with line numbers. Long files: read a range with offset (first line, from 1) and limit."
            parameters: {type: object, properties: {
                path: {type: string, description: "Relative to the working directory"}
                offset: {type: integer, description: "(Optional) first line, from 1"}
                limit: {type: integer, description: "(Optional) how many lines (default 400)"}
            }, required: [path]}
        }
        handler: {|x, ctx|
            let a = (ok-path $x.path)
            if not ($a | path exists) { return $"No file ($x.path)" }
            let off = ($x.offset? | default 1 | into int | [$in 1] | math max)
            let lim = ($x.limit? | default 400 | into int)
            let all = (open --raw $a | lines)
            # a line is cut at 2,000 characters and a read at 40,000: one-line data files (nuon, json) cannot flood the context
            let body = ($all | enumerate | skip ($off - 1) | first $lim | each {|l| let t = (if ($l.item | str length) > 2000 { ($l.item | str substring 0..<2000) + $"… [line cut: ($l.item | str length) characters]" } else { $l.item }); $"($l.index + 1)\t($t)" } | str join "\n")
            let body = (if ($body | str length) > 40000 { ($body | str substring 0..<40000) + "\n… [read cut at 40,000 characters: read a smaller range]" } else { $body })
            let more = if ($off - 1 + $lim) < ($all | length) { $"\n… ($all | length) lines in all; continue with offset ($off + $lim)" } else { '' }
            $body + $more
        }
    }
    ai-config-env-tools propose_edit {
        schema: {
            description: "Propose an edit to an existing file: replace old_string (which must occur exactly once) with new_string. The change is written to <path>.proposed for review; the file itself is not touched. Several edits to one file build on each other."
            parameters: {type: object, properties: {
                path: {type: string, description: "Relative to the working directory"}
                old_string: {type: string, description: "The exact text to replace, with enough lines around it to be unique"}
                new_string: {type: string, description: "The replacement"}
                rationale: {type: string, description: "One sentence: why"}
            }, required: [path old_string new_string rationale]}
        }
        handler: {|x, ctx|
            # a path naming the proposal itself means the file it proposes for (else the edit lands in x.proposed.proposed,
            # which neither the scratch copy nor the parse check reads, and the model chases a stale error)
            let a = (ok-path ($x.path | str replace -r '(\.proposed)+$' ''))
            let prop = $"($a).proposed"
            let base = if ($prop | path exists) { $prop } else if ($a | path exists) { $a } else { return $"No file ($x.path); use propose_write for a new file." }
            let src = (open --raw $base)
            let n = ($src | split row $x.old_string | length | $in - 1)
            # an insertion keeps its anchor inside new_string, so sending it again would paste it again: refuse it
            if ($n > 0 and ($src | str contains $x.new_string) and ($x.new_string | str contains $x.old_string)) {
                return "Already applied: the new text is in the proposal. Do not propose it again."
            }
            if $n == 0 and ($src | str contains $x.new_string) { return "Already applied: the new text is in the proposal. Do not propose it again." }
            if $n != 1 { return $"old_string occurs ($n) times in ($x.path); it must occur exactly once. Add surrounding lines." }
            # a Hebrew letter sent as its Arabic look-alike compiles and never matches: refuse it, naming the code point
            let stray = (stray-letters $src $x.new_string)
            if ($stray | is-not-empty) { return (stray-refusal $stray) }
            $src | str replace $x.old_string $x.new_string | save -f --raw $prop
            session-note ($x.path | str replace -r '(\.proposed)+$' '')
            $"Proposal recorded for ($x.path) \(($x.rationale)\). Do not propose the same change again."
        }
    }
    ai-config-env-tools propose_write {
        schema: {
            description: "Propose a new file: its whole content is written to <path>.proposed for review. Refused if the file already exists (use propose_edit)."
            parameters: {type: object, properties: {
                path: {type: string, description: "Relative to the working directory"}
                content: {type: string, description: "The whole file"}
                rationale: {type: string, description: "One sentence: why"}
            }, required: [path content rationale]}
        }
        handler: {|x, ctx|
            let a = (ok-path ($x.path | str replace -r '(\.proposed)+$' ''))
            if ($a | path exists) { return $"($x.path) exists; use propose_edit." }
            # a Hebrew letter sent as its Arabic look-alike compiles and never matches: refuse it in source files
            let ext = ($x.path | path parse | get extension? | default '')
            if $ext in ['nu' 'rs'] {
                let stray = (stray-letters '' $x.content)
                if ($stray | is-not-empty) { return (stray-refusal $stray) }
            }
            mkdir ($a | path dirname)
            $x.content | save -f --raw $"($a).proposed"
            session-note ($x.path | str replace -r '(\.proposed)+$' '')
            $"Proposal recorded: ($x.path) \(($x.rationale)\)."
        }
    }
    ai-config-env-tools patch_diff {
        schema: {
            description: "Show the session's proposals as a unified diff: each <path>.proposed against the file it proposes for, with project-relative names in the headers. A proposal for a file that does not exist yet shows whole, as added lines. With `path`, only that file's diff."
            parameters: {type: object, properties: {
                path: {type: string, description: "(Optional) show only this file's diff, relative to the working directory"}
            }}
        }
        handler: {|x, ctx|
            let root = (code-dir)
            let props = (session-proposals $root)
            let want = ($x.path? | default '')
            let props = if $want == '' { $props } else {
                let a = (ok-path ($want | str replace -r '(\.proposed)+$' ''))
                $props | where {|p| ($p | str replace -r '\.proposed$' '') == $a }
            }
            if ($props | is-empty) { return "No proposals." }
            $props | each {|p|
                let rel = ($p | path relative-to $root | str replace -r '\.proposed$' '')
                # a file that does not exist yet is /dev/null, so the proposal shows whole, as added lines
                let file = ($p | str replace -r '\.proposed$' '')
                let base = if ($file | path exists) { $file } else { '/dev/null' }
                let r = (do { ^diff -u --label $rel --label $rel $base $p } | complete)
                # diff exits 1 when the files differ: that is the diff, not a failure
                $r.stdout
            } | str join "\n"
        }
    }
    ai-config-env-tools run_nu {
        schema: {
            description: "Run Nushell in a copy of the working directory WITH your proposals applied (each <path>.proposed laid over its file), and see the output (time limit 60 s). Use it to try what you proposed: e.g. `use ai/code.nu *; my-command --flag x` runs your proposed version on the project's real data. Files over 64 MB are not in the copy: reach them by absolute path. Not for changing anything (propose changes instead)."
            parameters: {type: object, properties: {code: {type: string, description: "The Nushell code; its last value is printed"}}, required: [code]}
        }
        handler: {|x, ctx|
            if not ($env.AI_CODE_ALLOW_RUN? | default false) { return "Running code is not allowed in this session." }
            let sc = (proposal-scratch (code-dir) run)
            let r = (do { cd $sc.path; ^timeout 60 nu -c $x.code } | complete)
            let out = ($r.stdout | ansi strip | str substring 0..<4000)
            let err = ($r.stderr | ansi strip | str substring 0..<3000)
            if $r.exit_code == 0 { return $out }
            # a command that exists in the project but was not loaded reads as an unknown external: say where it is
            let unknown = ($err | parse --regex '`(?<n>[^`]+)` is neither a Nushell' | get -o 0.n)
            let here = if $unknown == null { null } else { where-defined $unknown $sc.path }
            $"exit ($r.exit_code)\n($err)(if $here != null { $"\n($here)" })\n($out)"
        }
    }
}

# Tools for writing Nushell (ported from nu-agent, github.com/mfnbc/nu-agent): documentation by meaning (the `nushell`
# corpus, ai-rag-nushell), the installed Nushell's own help, a parse check, the working directory read-only, and
# changes as proposals (`<path>.proposed`, never the file itself). Used by ai-code (ai/code.nu).
#
# The working directory is $env.AI_CODE_DIR (ai-code sets it; else the current directory); files outside it are
# refused. run_nu runs code only when $env.AI_CODE_ALLOW_RUN is true.
use ../../config.nu *
use ../../rag.nu [ai-rag-search]
use scratch.nu proposal-scratch

def code-dir [] { $env.AI_CODE_DIR? | default (pwd) | path expand }

# A path inside the working directory, absolute; null if it escapes.
def inside [p: string] {
    let root = (code-dir)
    let a = (if ($p | str starts-with '/') { $p } else { $root | path join $p }) | path expand -n
    if $a == $root or ($a | str starts-with $"($root)/") { $a } else { null }
}

# The parser's diagnostics as "line N: message" with the line quoted, plus the names that would run as external
# programs although no such program exists (an invented command parses as an external call, so the parser alone
# misses it). "OK" when both are clean.
# The parser's verdict on `code` (checked as a file of its own). With --near (the file it belongs to), it is checked in
# that file's directory, so its `use` paths resolve, and the commands that file (or its proposal) defines count as known.
export def nu-check [code: string, --near: string] {
    let dir = if $near != null and ($near | path dirname | path exists) { $near | path dirname } else { $nu.temp-dir? | default '/tmp' }
    let defs_in = {|text: string| $text | parse --regex '(?m)^\s*(?:export\s+)?def\s+(?:--\w+\s+)*[\x27"]?([^\s\x27"\[]+)' | get capture0 }
    let defined = if $near == null { [] } else {
        let texts = ([$near $"($near).proposed"] | where {|f| $f | path exists } | each {|f| open --raw $f })
        # the commands the file imports: `use ./m.nu [a b]` and `use ./m.nu name` name them, `use ./m.nu *` takes every def of m.nu
        let uses = ($texts | each {|t| $t | parse --regex '(?m)^\s*(?:export\s+)?use\s+(?<m>\S+)\s+(?<what>\[[^\]]*\]|\*|\S+)' } | flatten)
        let imported = ($uses | each {|u|
            let bare = (not ($u.what | str starts-with '['))
            if $u.what == '*' or $bare {
                let f = ($near | path dirname | path join ($u.m | str trim -c '"' | str trim -c "'"))
                # `use file name` imports one command from that file, not a package's mod.nu
                let f = if $bare {
                    if ($f | path type) == file { $f } else if ($"($f).nu" | path exists) { $"($f).nu" } else { '' }
                } else if ($f | path type) == file { $f } else if ($"($f).nu" | path exists) { $"($f).nu" } else if ($f | path join mod.nu | path exists) { $f | path join mod.nu } else { '' }
                if $f == '' { [] } else { do $defs_in (open --raw $f) }
            } else { $u.what | str trim -c '[' | str trim -c ']' | split row -r '\s+' | where {|x| $x != '' } | each {|x| $x | str trim -c '"' } }
        } | flatten)
        # a module of a package also sees what the package's mod.nu imported before it (a sibling module's commands
        # called in a closure resolve that way), so every name mod.nu imports counts as known
        let package = ($near | path dirname | path join mod.nu)
        let siblings = (if ($package | path exists) and ($near | path basename) != mod.nu {
            open --raw $package | parse --regex '(?m)^\s*(?:export\s+)?use\s+\S+\s+(?<what>\[[^\]]*\])' | get what
                | each {|w| $w | str trim -c '[' | str trim -c ']' | split row -r '\s+' | where {|x| $x != '' } | each {|x| $x | str trim -c '"' } } | flatten
        } else { [] })
        $texts | each {|t| do $defs_in $t } | flatten | append $imported | append $siblings | uniq }
    let f = (mktemp --tmpdir-path $dir --suffix .nu .ai-code-check-XXXXXXXX)
    $code | save -f --raw $f
    let r = (do { ^nu --no-config-file --ide-check 50 $f } | complete)
    rm -f $f
    let bytes = ($code | encode utf8)
    let lines = ($code | lines)
    let found = ($r.stdout | lines | each {|l| try { $l | from json } catch { null } } | compact
        | where {|d| $d.type? == 'diagnostic' } | select severity message span | uniq)
    # spans past the end of the code are in the modules it imports: counted, not attributed to a line of it
    let elsewhere = ($found | where {|d| $d.span.start >= ($code | encode utf8 | bytes length) } | length)
    let diags = ($found | where {|d| $d.span.start < ($code | encode utf8 | bytes length) }
        | each {|d|
            let n = ($bytes | bytes at 0..<([$d.span.start ($bytes | length)] | math min) | decode utf-8 | lines | length | [$in 1] | math max)
            $"line ($n): ($d.severity): ($d.message)\n    ($lines | get -o ($n - 1) | default '' | str trim)" })
    let unknown = (try { ast --flatten $code } catch { [] } | where shape == shape_external | get content | uniq
        | where {|c| not ($c | str starts-with '^') and $c not-in $defined and (which $c | is-empty) })
        | each {|c| $"`($c)` is not a Nushell command \(it would run as an external program, and none is installed\)" }
    let all = ($diags | append $unknown)
    let note = if $elsewhere > 0 { [$"\(($elsewhere) problem\(s\) inside the modules this code imports, not in it\)"] } else { [] }
    if ($all | is-empty) { ['OK'] | append $note | str join ' ' } else { $all | append $note | str join "\n" }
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
                if ($found | is-empty) { $"No command `($c)`, and none matching it." } else {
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
            if $n == 0 and ($src | str contains $x.new_string) { return "Already applied: the new text is in the proposal. Do not propose it again." }
            if $n != 1 { return $"old_string occurs ($n) times in ($x.path); it must occur exactly once. Add surrounding lines." }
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
            mkdir ($a | path dirname)
            $x.content | save -f --raw $"($a).proposed"
            session-note ($x.path | str replace -r '(\.proposed)+$' '')
            $"Proposal recorded: ($x.path) \(($x.rationale)\)."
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
            if $r.exit_code == 0 { $out } else { $"exit ($r.exit_code)\n($err)\n($out)" }
        }
    }
}

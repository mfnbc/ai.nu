# Tools for writing GDScript under review (Godot 4): the engine's own verdict on the proposals without applying them.
# check_gd_syntax compiles one script with `godot --check-only` in the scratch copy (proposals laid over a copy of the
# project, see scratch.nu): it catches parse errors, undeclared names, methods that do not exist and type mismatches,
# and runs gdlint with the project's own .gdlintrc on top. run_godot runs a test scene there (only when the session
# allows running code). search_godot_docs searches the `godot` corpus (ai-rag-godot): the installed engine's class
# reference and the GDScript guides. The project's .godot/ (the engine's import cache) is part of the scratch copy.
use ../../config.nu *
use ../../rag.nu [ai-rag-search]
use scratch.nu proposal-scratch

def code-dir [] { $env.AI_CODE_DIR? | default (pwd) | path expand }

# The gdlint of gdtoolkit, kept in ai-code's cache (pip install gdtoolkit into a venv there); null when absent.
def gdlint-bin [] {
    let b = ($nu.cache-dir | path join ai-code gdtoolkit bin gdlint)
    if ($b | path exists) { $b } else { null }
}

# What the engine printed, without its banner: the error lines with where they are.
def godot-diag [out: string] {
    $out | ansi strip | lines | where {|l| $l !~ '^Godot Engine v' and ($l | str trim) != '' } | str join "\n"
}

# The engine's and gdlint's verdict on one script of the project (with its proposal applied): "OK", or the problems.
export def gd-check [rel: string, --root: string] {
    let root = ($root | default (code-dir))
    let sc = (proposal-scratch $root check)
    let f = ($sc.path | path join $rel)
    if not ($f | path exists) { return $"($rel) does not exist \(or is outside the project\)" }
    let r = (do { cd $sc.path; ^timeout 60 godot --headless --path $sc.path --check-only --script $"res://($rel)" } | complete)
    let diag = (godot-diag $"($r.stdout)\n($r.stderr)")
    let engine = if ($diag =~ 'ERROR') { $diag } else { 'OK' }
    let lint = (gdlint-bin)
    let style = if $lint == null { 'gdlint is not installed' } else {
        let l = (do { cd $sc.path; ^$lint $rel } | complete)
        ($l.stdout + $l.stderr | ansi strip | str trim) }
    $"Engine: ($engine | str substring 0..<3000)\ngdlint: ($style | str substring 0..<2000)"
}

export-env {
    ai-config-env-tools search_godot_docs {
        schema: {
            description: "Search the Godot documentation by meaning: the installed engine's class reference (every class's properties, methods, signals and constants, exact for the version that runs the code) and the GDScript guides (basics, static typing, the style guide, warnings). Use it before calling a method, property, signal or constant you are not certain of: Godot 4 renamed a great deal from 3 and your memory of it may be out of date."
            parameters: {type: object, properties: {
                query: {type: string, description: "What you want to do or know, in plain words (e.g. 'Control focus_mode', 'Label horizontal alignment', 'static typing of arrays')"}
                k: {type: integer, description: "How many passages (default 5)"}
                source: {type: string, description: "(Optional) only passages whose source contains this, e.g. 'class:Control' (one class's reference), 'gdscript' (the guides)"}
            }, required: [query]}
        }
        handler: {|x, ctx|
            ai-rag-search ($env.AI_CODE_CORPUS? | default godot) $x.query -k ($x.k? | default 5) --source ($x.source? | default null)
                | each {|h| $"## ($h.title)  \(($h.source), score ($h.score | math round -p 3)\)\n($h.text)" } | str join "\n\n---\n\n"
        }
    }
    ai-config-env-tools check_gd_syntax {
        schema: {
            description: "The engine's verdict on one GDScript file of the project WITH your proposals applied (a scratch copy; the real files are untouched): parse errors, undeclared names, methods or constants that do not exist (also on the project's own scripts it uses), type mismatches, then gdlint's style findings under the project's .gdlintrc. Returns 'Engine: OK' when the script compiles. Call it after every proposal that touches a .gd file, and fix by proposing again."
            parameters: {type: object, properties: {
                path: {type: string, description: "The script, relative to the working directory (the project root with project.godot), e.g. scripts/rules/orbit_rules.gd"}
            }, required: [path]}
        }
        handler: {|x, ctx|
            let root = (code-dir)
            let abs = ($root | path join $x.path | path expand -n)
            if not ($abs | str starts-with $"($root)/") { return $"($x.path) is outside the working directory" }
            gd-check ($abs | path relative-to $root)
        }
    }
    ai-config-env-tools run_godot {
        schema: {
            description: "Run a test scene or script of the project headless in a copy WITH your proposals applied, and see the end of its output and its exit code (time limit 110 s). The project's checks print a count of what was wrong and exit 1 when anything is; run the check that holds the code you changed, e.g. res://tests/check_orbit_rules.tscn. Scene drivers (drive_*.tscn) need the frame rate pinned, which is done here. Not for changing anything (propose changes instead)."
            parameters: {type: object, properties: {
                target: {type: string, description: "A scene or script path as the engine takes it, e.g. res://tests/check_orbit_rules.tscn"}
            }, required: [target]}
        }
        handler: {|x, ctx|
            if not ($env.AI_CODE_ALLOW_RUN? | default false) { return "Running code is not allowed in this session." }
            if not ($x.target | str starts-with 'res://') or ($x.target | str contains '..') { return "target is a res:// path inside the project" }
            let sc = (proposal-scratch (code-dir) run)
            let r = (do { cd $sc.path; ^timeout 110 godot --headless --fixed-fps 60 --path $sc.path $x.target } | complete)
            let text = (godot-diag $"($r.stdout)\n($r.stderr)")
            let tail = if ($text | str length) > 4000 { $"[... earlier output cut]\n($text | str substring (($text | str length) - 4000)..)" } else { $text }
            $"exit ($r.exit_code)\n($tail)"
        }
    }
}

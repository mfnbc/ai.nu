# The project's own checks, run on the working directory with the session's proposals applied: the measurements a
# reviewer would take (a test subset, a diff of a generated artifact against the committed code, a probe). A project
# declares them in .ai-code-checks.nuon, a list of {name, description, run, timeout?}: `run` is Nushell, run in the
# scratch copy (scratch.nu) with $env.AI_CODE_REAL_DIR set to the project itself, so a check can compare the proposals
# against the committed code. Runs only when the session allows running code.
use ../../config.nu *
use scratch.nu proposal-scratch

def code-dir [] { $env.AI_CODE_DIR? | default (pwd) | path expand }

def checks [] {
    let f = (code-dir | path join .ai-code-checks.nuon)
    if ($f | path exists) { open $f } else { [] }
}

export-env {
    ai-config-env-tools project_checks {
        schema: {
            description: "List the project's own checks (name and what each measures). Run one with project_check. A check measures what your proposals change across the project's data; run the relevant one before your final answer and report its summary."
            parameters: {type: object, properties: {}, required: []}
        }
        handler: {|x, ctx|
            let c = (checks)
            if ($c | is-empty) { return "This project declares no checks (.ai-code-checks.nuon)." }
            $c | each {|r| $"($r.name): ($r.description)" } | str join "\n"
        }
    }
    ai-config-env-tools project_check {
        schema: {
            description: "Run one of the project's checks (see project_checks) on the working directory WITH your proposals applied. Returns its output: typically what changed against the committed code. Slow checks may take minutes."
            parameters: {type: object, properties: {name: {type: string, description: "The check's name, as project_checks lists it"}}, required: [name]}
        }
        handler: {|x, ctx|
            if not ($env.AI_CODE_ALLOW_RUN? | default false) { return "Running code is not allowed in this session." }
            let c = (checks | where name == $x.name)
            if ($c | is-empty) { return $"No check named ($x.name); project_checks lists them." }
            let c = ($c | first)
            let root = (code-dir)
            let sc = (proposal-scratch $root run)
            let r = (with-env {AI_CODE_REAL_DIR: $root} { do { cd $sc.path; ^timeout ($c.timeout? | default 900) nu -c $c.run } | complete })
            let out = ($r.stdout | ansi strip | str substring 0..<6000)
            let err = ($r.stderr | ansi strip | lines | last 30 | str join "\n" | str substring 0..<3000)
            let applied = if $sc.proposals == 0 { 'no proposals' } else { $"($sc.proposals) proposal\(s\) applied" }
            if $r.exit_code == 0 { $"OK \(($applied)\)\n($out)" } else { $"exit ($r.exit_code) \(($applied)\)\n($err)\n($out)" }
        }
    }
}

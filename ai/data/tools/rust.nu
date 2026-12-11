# Tools for Rust work under review (Nushell plugins): the compiler's verdict on the proposals without applying them.
# cargo_check copies the crate to a scratch directory, lays every <path>.proposed over its file, and runs cargo check
# (or cargo test, when the session allows running code) there. The build shares the crate's own target directory,
# so dependencies stay compiled; check and test builds never touch the release binaries a shell has registered.
use ../../config.nu *

def code-dir [] { $env.AI_CODE_DIR? | default (pwd) | path expand }

export-env {
    ai-config-env-tools cargo_check {
        schema: {
            description: "Compile a Rust crate in the working directory WITH your proposals applied (the <path>.proposed files, laid over a scratch copy; the real files are untouched). Returns the compiler's errors and warnings, or OK. With tests: true, runs cargo test instead (only when the session allows running code). Call it after proposing, and fix by proposing again."
            parameters: {type: object, properties: {
                crate: {type: string, description: "The crate's directory (the one with Cargo.toml), relative to the working directory; '.' for the working directory itself"}
                tests: {type: boolean, description: "(Optional) run cargo test rather than cargo check"}
            }, required: [crate]}
        }
        handler: {|x, ctx|
            let root = (code-dir)
            let dir = ($root | path join ($x.crate? | default '.') | path expand -n)
            if not ($dir == $root or ($dir | str starts-with $"($root)/")) { return $"($x.crate) is outside the working directory" }
            if not ($dir | path join Cargo.toml | path exists) { return $"No Cargo.toml in ($x.crate)" }
            let tests = ($x.tests? | default false)
            if $tests and not ($env.AI_CODE_ALLOW_RUN? | default false) { return "Running tests is not allowed in this session; cargo_check without tests compiles only." }
            let name = ($dir | path basename)
            let scratch = ($nu.cache-dir | path join ai-code check $"($name)-($dir | hash sha256 | str substring 0..<10)")
            mkdir $scratch
            ^rsync -a --delete --exclude target --exclude .git --exclude '*.proposed' $"($dir)/" $"($scratch)/"
            # the proposals over their files
            let props = (cd $dir; glob '**/*.proposed' --exclude [target/** .git/**])
            for p in $props {
                let rel = ($p | path relative-to $dir | str replace -r '\.proposed$' '')
                mkdir ($scratch | path join $rel | path dirname)
                cp -f $p ($scratch | path join $rel)
            }
            let cmd = if $tests { [test --message-format short] } else { [check --all-targets --message-format short] }
            let r = (with-env {CARGO_TARGET_DIR: ($dir | path join target)} { do { cd $scratch; ^timeout 900 cargo ...$cmd } | complete })
            # the diagnostics (cargo writes them to stderr), without the progress lines
            let diag = ($r.stderr | ansi strip | lines | where {|l| not ($l =~ '^\s*(Compiling|Checking|Finished|Running|Blocking|Updating|Locking|Downloaded|Downloading)\b') }
                | str join "\n" | str trim)
            let applied = if ($props | is-empty) { 'no proposals' } else { $"($props | length) proposal\(s\) applied" }
            let results = ($r.stdout | ansi strip | lines | where {|l| $l =~ '^test result' } | str join "\n")
            let out = if $r.exit_code == 0 {
                if $tests { $"OK \(($applied)\)\n($results)" } else if $diag == '' { $"OK \(($applied)\)" } else { $"OK with warnings \(($applied)\):\n($diag)" }
            } else { $"FAILED \(($applied)\):\n($diag)\n($r.stdout | ansi strip | lines | where {|l| $l =~ 'FAILED|panicked|test result' } | str join "\n")" }
            $out | str substring 0..<8000
        }
    }
}

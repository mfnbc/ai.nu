# The working directory as it would be with the session's proposals applied: a scratch copy (in $nu.cache-dir) with
# the session's <path>.proposed laid over its file. The real files are untouched; run_nu and cargo_check run there.
# Each session (AI_CODE_SESSION, set by ai-code) gets its own copy — ai-code/<use>/<project>-<hash>/<session> — and
# lays over only the proposals its own propose tools listed in the session's list file
# (ai-code/sessions/<session>.txt); without a session, one shared copy under .../shared takes every proposal. So two
# sessions at once no longer rsync --delete under each other, and each sees only its own proposals.
# Not copied: target/ and target-review/ (cargo's output), .git/, files over 64 MB (a project's large data), and what
# the project's .ai-code-ignore lists (rsync exclude patterns, one per line: data directories, scratch); the code
# reaches those by absolute path, or, listed in the project's .ai-code-link, through a link in the copy.

# Make the directories of `rel` in the copy its own. Where one of them is a link to real data, the link is opened: a real
# directory takes its place, holding a link to each of the target's entries. So a proposal under a linked directory lands
# in the copy, and everything beside it is still read through the links.
def own-path [scratch: path, rel: string] {
    let parts = ($rel | path dirname | path split | where {|x| $x not-in ['' '.'] })
    for n in 1..<(($parts | length) + 1) {
        let at = ($scratch | path join ...($parts | first $n))
        if ($at | path type) == symlink {
            let target = (^readlink -f $at | str trim)
            ^rm -- $at
            mkdir $at
            ls -a $target | get name | each {|e| ^ln -s $e ($at | path join ($e | path basename)) } | ignore
        }
    }
    mkdir ($scratch | path join $rel | path dirname)
}

# The session's proposals in `dir`: the absolute paths of the <path>.proposed files. With AI_CODE_SESSION, exactly the
# ones its propose tools listed (the list file ai-code/sessions/<session>.txt, one project-relative path per line) that
# still exist; without one, every <path>.proposed in the project.
export def session-proposals [dir: path]: nothing -> list<string> {
    let session = ($env.AI_CODE_SESSION? | default '')
    if $session == '' {
        (cd $dir; glob '**/*.proposed' --exclude [**/target/** **/target-review/** **/.git/**])
    } else {
        let list = ($nu.cache-dir | path join ai-code sessions $"($session).txt")
        if not ($list | path exists) { return [] }
        (open --raw $list | lines | each {|l| $l | str trim } | where {|l| $l != '' } | uniq
            | each {|rel| let p = $"($dir | path join $rel).proposed"; if ($p | path exists) { $p } else { null } } | compact)
    }
}

# The scratch copy of `dir` for `use` (a kind: run, check), brought up to date. Returns {path, proposals}.
export def proposal-scratch [dir: path, use: string] {
    let name = ($dir | path basename)
    let base = ($nu.cache-dir | path join ai-code $use $"($name)-($dir | hash sha256 | str substring 0..<10)")
    let session = ($env.AI_CODE_SESSION? | default '')
    let scratch = if $session == '' { $base | path join shared } else { $base | path join $session }
    mkdir $scratch
    let ignore = ($dir | path join .ai-code-ignore)
    let extra = if ($ignore | path exists) { [--exclude-from $ignore] } else { [] }
    ^rsync -a --delete --delete-excluded --max-size=64M --exclude target --exclude target-review --exclude .git --exclude '*.proposed' ...$extra $"($dir)/" $"($scratch)/"
    # the directories the code reads its data from (the project's .ai-code-link, one per line, # for comments), linked into
    # the copy so the code runs on real data; what is written through a link reaches the real files, so code under test
    # takes its output paths as flags. A line `name = target` links `name` in the copy to `target` (both relative to the
    # project): a read-only copy of a database can stand in for the live one.
    let link = ($dir | path join .ai-code-link)
    if ($link | path exists) {
        for l in (open --raw $link | lines | each {|l| $l | str trim } | where {|l| $l != '' and not ($l | str starts-with '#') }) {
            let parts = ($l | split row '=' | each {|p| $p | str trim | str trim -c '/' })
            let d = ($parts | first)
            let target = ($dir | path join ($parts | last))
            let at = ($scratch | path join $d)
            # a link already there is replaced: it may point at an older target, or at nothing (`path exists` is false for
            # a dangling link, yet ln refuses its name); a real file or directory of the copy is left alone
            if ($target | path exists) and ($at | path type) in [null symlink] { mkdir ($at | path dirname); ^ln -sfn $target $at }
        }
    }
    # the proposals laid over the copy: with a session, exactly the ones its propose tools listed (the list file
    # ai-code/sessions/<session>.txt, one project-relative path per line) that still exist; without one, every
    # <path>.proposed in the project, as before
    let props = (session-proposals $dir)
    for p in $props {
        let rel = ($p | path relative-to $dir | str replace -r '\.proposed$' '')
        own-path $scratch $rel
        # the file itself may be a link by now: replaced, never written through
        ^cp --remove-destination -- $p ($scratch | path join $rel)
    }
    {path: $scratch, proposals: ($props | length)}
}

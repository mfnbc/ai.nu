# The working directory as it would be with the session's proposals applied: a scratch copy (in $nu.cache-dir) with
# every <path>.proposed laid over its file. The real files are untouched; run_nu and cargo_check run there.
# Not copied: target/ and .git/, files over 64 MB (a project's large data), and what the project's .ai-code-ignore lists
# (rsync exclude patterns, one per line: data directories, scratch); the code reaches those by absolute path.

# The scratch copy of `dir` for `use` (a kind: run, check), brought up to date. Returns {path, proposals}.
export def proposal-scratch [dir: path, use: string] {
    let name = ($dir | path basename)
    let scratch = ($nu.cache-dir | path join ai-code $use $"($name)-($dir | hash sha256 | str substring 0..<10)")
    mkdir $scratch
    let ignore = ($dir | path join .ai-code-ignore)
    let extra = if ($ignore | path exists) { [--exclude-from $ignore] } else { [] }
    ^rsync -a --delete --delete-excluded --max-size=64M --exclude target --exclude .git --exclude '*.proposed' ...$extra $"($dir)/" $"($scratch)/"
    let props = (cd $dir; glob '**/*.proposed' --exclude [**/target/** **/.git/**])
    for p in $props {
        let rel = ($p | path relative-to $dir | str replace -r '\.proposed$' '')
        mkdir ($scratch | path join $rel | path dirname)
        cp -f $p ($scratch | path join $rel)
    }
    {path: $scratch, proposals: ($props | length)}
}

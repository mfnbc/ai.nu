# Does another contract do as well as the current one? The same finished cards, done again under each contract.
#
#   nu tests/eval/run.nu verify                                          every case, without a model
#   nu tests/eval/run.nu --arms '[now=ai/data/contracts short=<dir>]' --out <dir>
#   nu tests/eval/run.nu report <dir>
#
# An arm is a directory of contracts, <dir> or <name>=<dir>; relative paths start from the current directory. A case
# (cases.nuon) is a finished card:
#   commit      the project before the card's fix; `fix` is the commit that holds it (verify only)
#   body        the card's brief, without its log
#   check       fails at `commit` with a message that matches `fails_with`, passes at `fix`
#   data        files git ignores that the check reads (globs in the project), copied, never linked
#   crate       the Rust crate the check builds
#
# A run gets its own export of `commit`: no .git and no board/, for the fix and the card's log are in them. Everything
# is under $nu.cache-dir/ai-code-eval: <pid>-<random> for a run, removed after it, and the two cargo target directories,
# which stay. A run that broke off (the server, not the contract) leaves no row and stops the evaluation; the same
# command goes on from there.

const AI = (path self ../../ai)
const ROOT = (path self ../..)
const CASES = (path self cases.nuon)
const TIME_LIMIT = 600    # seconds a check may take; within a session, ai-code gives it 120

def work-dir [] { $nu.cache-dir | path join ai-code-eval }

# Where a build of the crate goes, and how: one target directory for all runs, so only the crate itself is compiled
# again. Optimization is off: the checks are unit tests, and within a session they have 120 seconds.
def cargo-env [] {
    {CARGO_TARGET_DIR: (work-dir | path join target), CARGO_PROFILE_RELEASE_OPT_LEVEL: '0', CARGO_PROFILE_RELEASE_DEBUG: '0'}
}

def fail [msg: string] { error make --unspanned {msg: $msg} }

# A list given to a script arrives as text: '[a b]', 'a b' or 'a,b'.
def as-list []: any -> list<string> {
    let v = $in
    if ($v | describe) =~ '^list' { $v } else { $v | default '' | str trim -c '[' | str trim -c ']' | split row -r '[\s,]+' | where {|x| $x != '' } }
}

def pick-cases [ids: any] {
    let all = (open $CASES)
    let ids = ($ids | as-list)
    let unknown = ($ids | where {|i| $i not-in $all.id })
    if ($unknown | is-not-empty) { fail $"no case ($unknown | str join ', '); there are ($all.id | str join ', ')" }
    if ($ids | is-empty) { $all } else { $all | where id in $ids }
}

# `repo`: '.' is this repository; another is a path, ~ allowed
def repo-path [case: record] { if $case.repo == '.' { $ROOT | path expand } else { $case.repo | path expand } }

# The directories of runs whose process is gone (one that was interrupted).
def sweep [] {
    mkdir (work-dir)
    let alive = (ps | get pid | into string)
    ls (work-dir) | where type == dir | get name | where {|d| ($d | path basename) =~ '^\d+-' }
        | where {|d| ($d | path basename | split row '-' | first) not-in $alive } | each {|d| clean $d } | ignore
}

# Remove a run's directory and ai-code's scratch copies of the project in it. rm does not follow links.
def clean [dir: path] {
    for p in (ls $dir | get name) {
        let name = $"($p | path basename)-($p | hash sha256 | str substring 0..<10)"
        for use in [run check] { ^rm -rf -- ($nu.cache-dir | path join ai-code $use $name) }
    }
    ^rm -rf -- $dir
}

# The project at `rev`, in a directory of its own; returns its path. Files take the time of now (tar -m): cargo compares
# times, and the target directory is shared.
def checkout [case: record, rev: string] {
    let repo = (repo-path $case)
    let dir = (work-dir | path join $"($nu.pid)-(random chars --length 8 | str lowercase)" ($repo | path basename))
    # a checkout of ai.nu may be a worktree under any name
    let dir = (if $case.repo == '.' { $dir | path dirname | path join ai.nu } else { $dir })
    mkdir $dir
    let tar = $"($dir).tar"
    ^git -C $repo archive --format=tar -o $tar $rev
    ^tar -x -m -f $tar -C $dir
    ^rm -rf -- $tar ($dir | path join board)
    for g in ($case.data? | default []) {
        let files = (glob ($repo | path join $g))
        if ($files | is-empty) { fail $"($case.id): no file for ($g) in ($repo)" }
        for f in $files {
            let to = ($dir | path join ($f | path relative-to $repo))
            mkdir ($to | path dirname)
            cp $f $to
        }
    }
    $dir
}

# Run `work` on a checkout, and remove the checkout whatever happens.
def with-checkout [case: record, rev: string, work: closure] {
    let dir = (checkout $case $rev)
    let r = (try { {ok: (do $work $dir)} } catch {|e| {error: $e.msg} })
    clean ($dir | path dirname)
    if $r.error? != null { fail $r.error }
    $r.ok
}

# The case's check, run in `dir`: {ok, text, why}.
def run-check [case: record, dir: path] {
    # sources newer than any build in the shared target directory: they are compiled again, not taken for an earlier run's
    if $case.crate? != null { ^find ($dir | path join $case.crate src) -name '*.rs' -exec touch '{}' + }
    let r = (with-env (cargo-env) { do { cd $dir; ^timeout -k 5 $TIME_LIMIT nu -c $case.check } | complete })
    # on one line, the error's message is what follows its x
    let text = ($"($r.stdout)\n($r.stderr)" | ansi strip | str replace -ra '\s*\n[\s|]*' ' ' | str trim)
    let why = (if $r.exit_code in [124 137] { $"stopped after ($TIME_LIMIT) s" } else { $text | parse --regex ' x (?<m>.*)' | get -o 0.m | default $text })
    {ok: ($r.exit_code == 0), text: $text, why: ($why | str substring -g 0..<90)}
}

# Every case without a model: the check fails before the fix, for the reason the case names, and passes with it.
def "main verify" [
    --cases: any    # ids (default: all)
] {
    sweep
    let rows = (pick-cases $cases | each {|case|
        print -e $case.id
        let before = (with-checkout $case $case.commit {|d| run-check $case $d })
        let t = (date now)
        let after = (with-checkout $case $case.fix {|d| run-check $case $d })
        let reason = $before.text =~ $case.fails_with
        {case: $case.id, contract: $case.contract, before: (if $before.ok { 'PASSES' } else if $reason { 'fails' } else { 'fails, other reason' }),
         fixed: (if $after.ok { 'passes' } else { $"FAILS: ($after.why)" }), check: ((date now) - $t | format duration sec),
         ok: ((not $before.ok) and $reason and $after.ok), why: $before.why}
    })
    print ($rows | table --index false --width 200)
    if not ($rows | all {|r| $r.ok }) { exit 1 }
}

# The arms: {name, dir}.
def read-arms [arms: any] {
    let list = ($arms | as-list | each {|a|
        let p = ($a | parse --regex '^(?:(?<name>[^=/]+)=)?(?<dir>.+)$' | first)
        let dir = ($p.dir | path expand)
        if ($dir | path type) != dir { fail $"no directory ($dir)" }
        {name: (if ($p.name | default '') == '' { $dir | path basename } else { $p.name }), dir: $dir}
    })
    if ($list | is-empty) { fail "name the arms: --arms '[now=ai/data/contracts short=<dir>]'" }
    if ($list.name | uniq | length) < ($list | length) { fail "two arms have the same name: use <name>=<dir>" }
    $list
}

# The contract an arm runs a case with: its lineage. ai.nu falls back to its own contract where a directory lacks one,
# and a loader without `extends` would run half a contract; both would measure something else in silence.
def lineage [arm: record, contract: string] {
    let file = ($arm.dir | path join $"($contract | str replace -a '-' '_').toml")
    if not ($file | path exists) { fail $"arm ($arm.name) has no contract ($contract) \(($file))" }
    let r = (^nu -c $"use ($AI) *; ai-contract-load ($contract) --dir '($arm.dir)' | to nuon" | complete)
    if $r.exit_code != 0 { fail $"arm ($arm.name): ($r.stderr | ansi strip)" }
    let c = ($r.stdout | from nuon)
    if (open $file).metadata.extends? != null and $c.lineage? == null { fail $"($contract) in arm ($arm.name) extends another, and this checkout's ai-contract-load does not read `extends`" }
    $c.lineage? | default [$"($c.metadata.name) v($c.metadata.version)"]
}

# Build the crate at the checkout, so that no session pays for the dependencies: as ai-code's cargo_check does (its
# target directory, target-review, is a link to a shared one) and as the case's check does.
def build [case: record, dir: path] {
    if $case.crate? == null { return }
    let crate = ($dir | path join $case.crate)
    let review = (work-dir | path join target-review)
    mkdir $review
    ^ln -s $review ($crate | path join target-review)
    cd $crate
    with-env {CARGO_TARGET_DIR: $review} { ^cargo check -q --all-targets; ^cargo test -q --no-run }
    with-env (cargo-env) { ^cargo test -q --release --no-run }
}

# One session and its check: a row.
def run-one [case: record, arm: record, lineage: list<string>, purpose: string] {
    with-checkout $case $case.commit {|dir|
        build $case $dir
        let run = ($dir | path dirname)
        let job = ($run | path join job.nuon)
        let result = ($run | path join result.nuon)
        {task: $case.body, files: $case.files, dir: $dir, purpose: $purpose, contract: $case.contract, contracts: $arm.dir, try: $case.check} | save $job
        let code = $"use ($AI) *; let j = \(open ($job)); ai-code $j.task --dir $j.dir --files $j.files --purpose $j.purpose --contract $j.contract --contracts $j.contracts --allow-run --try $j.try | save ($result)"
        let start = (date now)
        # a process of its own; what it does is printed as it goes. No card: the board's tools are off
        with-env (cargo-env | merge {AI_BOARD_CARD: ''}) { cd $dir; ^nu -c $code }
        let minutes = (((date now) - $start) / 1min | math round -p 1)
        let r = (open $result)
        let log = (open $r.log)
        let proposed = (^find $dir -name '*.proposed' -type f | lines)
        for p in $proposed { mv -f $p ($p | str replace -r '(\.proposed)+$' '') }
        let check = (if ($proposed | is-empty) { {ok: false, why: 'nothing proposed'} } else { run-check $case $dir })
        print -e $"($case.id) ($arm.name): (if $check.ok { 'pass' } else { $'FAIL: ($check.why)' })"
        let messages = ($log.req.messages | where {|m| ($m.content? | describe) == string })
        # failed runs: run_nu, cargo_check and project_check calls that ended in an error, and failed tries after a proposal
        let calls = ($log.tools | where tool in [run_nu cargo_check project_check] | where result =~ '^(exit [1-9]|FAILED|Error: )' | length)
        let tries = ($messages | where role == user | where content =~ '^\[Automatic checks' | where content =~ '(?m)^Try \(.*\): exit [1-9]' | length)
        {case: $case.id, arm: $arm.name, contract: $case.contract, lineage: $lineage, pass: $check.ok, finished: $r.finished,
         turns: $r.turns, minutes: $minutes, system_chars: ($messages | where role == system | get content | str join | str length -g),
         failed_runs: ($calls + $tries), log: $r.log}
    }
}

# Every case under every arm, one session at a time; a row per run in <out>/results.nuon as it finishes.
def main [
    --arms: any                      # '[<dir or name=dir> ...]'
    --cases: any                     # ids (default: all)
    --purpose: string = 'reasoner'
    --repeat: int = 1                # runs of each case under each arm, those already in <out> included
    --out: path                      # where results.nuon is
] {
    if $out == null { fail "--out <dir>: where the results go" }
    let out = ($out | path expand)
    let arms = (read-arms $arms)
    let cases = (pick-cases $cases)
    let lineages = ($arms | each {|a| $cases.contract | uniq | each {|c| {arm: $a.name, contract: $c, lineage: (lineage $a $c)} } } | flatten)
    let file = ($out | path join results.nuon)
    mkdir $out
    let rows = (if ($file | path exists) { open $file } else { [] })
    # a contract that changed since is another arm
    for l in $lineages {
        if ($rows | any {|r| $r.arm == $l.arm and $r.contract == $l.contract and $r.lineage != $l.lineage }) {
            fail $"($file) holds runs of arm ($l.arm) with another version of ($l.contract): give the arm another name, or use another --out"
        }
    }
    sweep
    # the arms take turns within a case, and each case starts with the next arm, so a slow spell falls on all of them
    let plan = (1..$repeat | each {|n| $cases | enumerate | each {|c|
        let shift = (($c.index + $n - 1) mod ($arms | length))
        $arms | skip $shift | append ($arms | first $shift) | each {|a| {case: $c.item, arm: $a, n: $n} } } } | flatten | flatten)
    let todo = ($plan | where {|p| ($rows | where case == $p.case.id and arm == $p.arm.name | length) < $p.n })
    print -e $"($todo | length) sessions to run, ($plan | length | $in - ($todo | length)) done"
    for t in ($todo | enumerate) {
        print -e $"(ansi cyan)[($t.index + 1)/($todo | length)] ($t.item.case.id) ($t.item.arm.name)(ansi reset)"
        let l = ($lineages | where arm == $t.item.arm.name and contract == $t.item.case.contract | first | get lineage)
        let row = (run-one $t.item.case $t.item.arm $l $purpose)
        # written whole beside it and moved, so an interrupted write loses nothing
        (if ($file | path exists) { open $file } else { [] }) | append $row | to nuon --indent 1 | save -f $"($file).new"
        mv -f $"($file).new" $file
    }
    main report $out
}

def median []: list -> any { if ($in | is-empty) { null } else { $in | math median | math round -p 1 } }

# The results in <out>, an arm a row, then a case a row.
def "main report" [out: path] {
    let rows = (open ($out | path join results.nuon))
    let summary = {|r| {runs: ($r | length), passes: ($r | where pass | length), finished: ($r | where finished | length), turns: ($r.turns | median),
        minutes: ($r.minutes | median), system_chars: ($r.system_chars | median), failed_runs: ($r.failed_runs | math sum)} }
    print 'By arm (turns, minutes, system_chars: medians; failed_runs: the sum)'
    print ($rows | group-by arm --to-table | each {|g| {arm: $g.arm} | merge (do $summary $g.items) } | table --index false --width 200)
    # an arm of several contracts is several sizes of system prompt
    print 'By arm and contract'
    print ($rows | insert lineage_text {|r| $r.lineage | str join ' + ' } | group-by arm lineage_text --to-table
        | each {|g| {arm: $g.arm, contract: $g.lineage_text} | merge (do $summary $g.items) } | table --index false --width 200)
    print 'By case: passes/runs, median turns, median minutes, failed runs'
    let arms = ($rows.arm | uniq)
    print ($rows | group-by case --to-table | each {|g|
        $arms | reduce -f {case: $g.case} {|a, acc|
            let r = ($g.items | where arm == $a)
            $acc | insert $a (if ($r | is-empty) { '' } else { let s = (do $summary $r); $"($s.passes)/($s.runs)  ($s.turns)t  ($s.minutes)m  ($s.failed_runs)f" })
        } } | table --index false --width 200)
}

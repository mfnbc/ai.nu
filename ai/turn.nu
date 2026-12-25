# A token ring: several projects share one server that answers one request at a time. Each waits until it is this
# project's turn, holds it for one whole job, then passes it on. No process hands out work; whoever waits looks for its
# turn itself. State lives in $env.AI_TURNS, default `$nu.cache-dir | path join ai-code turns`, one directory per
# server, holding three things: a `wait` directory with one file per job (its name is the order of coming), a `last`
# file with the project that had the last turn, and a `holder` directory with one file saying who holds it. The holder
# and the waiters are told alive by ai/board.nu's process-start, as a card's claim is.
#
# The ring: after a job the turn goes to the next waiting project by name, round to the first; a project with nothing
# waiting is skipped. Several jobs of one project take one turn each, in the order they came. A holder or a waiter whose
# process is gone is passed over. A turn within a turn on the same server runs at once.

use board.nu process-start

def turns-dir [] { $env.AI_TURNS? | default ($nu.cache-dir | path join ai-code turns) }
def server-dir [server: string] { (turns-dir) | path join ($server | str replace -a '/' '_') }
def holder-dir [server: string] { server-dir $server | path join holder }
def wait-dir [server: string] { server-dir $server | path join wait }
def last-file [server: string] { server-dir $server | path join last }

# The project that had the last turn, '' when there was none.
def read-last [server: string] {
    (try { open --raw (last-file $server) | str trim } catch { '' })
}

# The holder: {by, pid, start, time, file}; null when nobody holds it.
def read-holder [server: string] {
    let d = (holder-dir $server)
    let f = (try { ls $d | get name | where {|n| $n ends-with '.nuon' } | get -o 0 } catch { return null })
    if $f == null { return null }
    try { open $f | insert file $f } catch { null }
}

# The waiters: one row per job, {project, pid, start, time, file}, in the order they came (the file's name sorts by the
# time it joined).
def read-waiters [server: string] {
    let d = (wait-dir $server)
    if not ($d | path exists) { return [] }
    (ls $d | get name | sort | each {|f|
        try { open $f | insert file $f } catch { null }
    } | compact)
}

# Is a waiter's process alive? A waiter whose process is gone is passed over.
def waiter-live [w: record] { (process-start $w.pid) == $w.start }

# The next turn: sort the project names of the living waiters; the first name after `last`, else the first name; of that
# project the oldest file. null when nobody waits. A pure function.
export def next-turn [waiters: table, last: string] {
    let live = ($waiters | where {|w| waiter-live $w })
    if ($live | is-empty) { return null }
    let names = ($live | get project | uniq | sort)
    let after = ($names | enumerate | where {|x| $x.item > $last } | get -o 0.index)
    let name = (if $after == null { $names | get -o 0 } else { $names | get $after })
    # of that project the oldest file: the waiters are in the order they came
    $live | where project == $name | get -o 0
}

# Is the next turn the job whose wait file this is? Wait files of processes that are gone are removed on the way.
def my-turn [server: string, file: string] {
    let waiters = (read-waiters $server)
    for w in ($waiters | where {|w| not (waiter-live $w) }) { ^rm -f -- $w.file }
    let next = (next-turn $waiters (read-last $server))
    $next != null and ($next.file | path basename) == ($file | path basename)
}

# Take the holder or return false: make a directory of your own beside holder with your file already in it, then rename
# it onto holder. Rename is atomic: it fails with exit code 1 when holder has a file in it, and succeeds when holder is
# absent or empty, so the holder is never without its name.
def take-holder [server: string, by: string, pid: int] {
    let base = (server-dir $server)
    mkdir $base
    let cand = ($base | path join $"(random chars --length 12).cand")
    mkdir $cand
    {by: $by, pid: $pid, start: (process-start $pid), time: (date now | format date '%Y-%m-%d %H:%M:%S')}
        | to nuon | save --raw ($cand | path join $"(random chars --length 12).nuon")
    let r = (^mv -T -- $cand (holder-dir $server) | complete)
    if $r.exit_code != 0 { ^rm -rf -- $cand; return false }
    true
}

# Free the holder, but only the file you read, never the directory: an empty holder is a free one, so nobody can remove
# the claim that follows.
def free-holder [file: string] {
    if $file == '' { return }
    ^rm -f -- $file
}

# Write the project that had the last turn.
def write-last [server: string, project: string] {
    $project | save -f --raw (last-file $server)
}

# Wait until it is this project's turn, run the job, pass the turn on, return the job's value. --project: the name of
# the project; default, the name of the current directory.
export def ai-turn [server: string, job: closure, --project: string] {
    let project = ($project | default (pwd | path basename))
    let pid = $nu.pid
    # a turn within a turn on the same server runs at once: the holder is this very process
    if (read-holder $server).pid? == $pid { return (do $job) }
    mkdir (wait-dir $server)
    let file = (wait-dir $server | path join $"(date now | into int)-($pid)-(random chars --length 6).nuon")
    {project: $project, pid: $pid, start: (process-start $pid), time: (date now | format date '%Y-%m-%d %H:%M:%S')}
        | to nuon | save --raw $file
    mut said = false
    loop {
        # a dead holder is passed over: remove exactly the file you read, never the directory
        let h = (read-holder $server)
        if $h != null and (process-start $h.pid) != $h.start {
            free-holder $h.file
            continue
        }
        # is it this job's turn? then take it; the rename is atomic, so of two takers only one wins
        if $h == null and (my-turn $server $file) and (take-holder $server $project $pid) {
            # look once more: a turn may have been held and passed on between the look and the take
            if (my-turn $server $file) { break }
            free-holder ((read-holder $server).file? | default '')
        }
        # say it once: who holds the turn, and since when
        if not $said and $h != null {
            $said = true
            print -e $"($project) waits for the turn on ($server): ($h.by) holds it since ($h.time)"
        }
        sleep 200ms
    }
    let r = (try { {v: (do $job)} } catch {|e| {e: $e.msg} })
    # when you hold it: remove your wait file, write last, then remove your holder file, and pass the turn on
    ^rm -f -- $file
    write-last $server $project
    free-holder ((read-holder $server).file? | default '')
    if ($r.e? | default null) != null { error make --unspanned {msg: $r.e} }
    $r.v
}

# One row per server: server, holder (project), since, waiting (projects in the order of their turns).
export def ai-turns [] {
    let base = (turns-dir)
    if not ($base | path exists) { return [] }
    ls $base | where type == dir | get name | path basename | each {|server|
        let h = (read-holder $server)
        let waiting = (read-waiters $server | where {|w| waiter-live $w } | get project | uniq)
        {server: $server, holder: (if $h == null { '' } else { $h.by }), since: (if $h == null { null } else { $h.time }), waiting: $waiting}
    }
}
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
use config.nu [ai-purpose ai-purpose-session]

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

# The project name: --project, else the text of the nearest .ai-project file at --dir or above, else the directory's name.
def find-project [project?: string, dir?: path] {
    if $project != null { return $project }
    let d = ($dir | default (pwd)) | path expand
    mut cur = $d
    loop {
        let f = ($cur | path join .ai-project)
        if ($f | path exists) {
            let text = (open --raw $f | str trim)
            if ($text | is-not-empty) { return $text }
        }
        let parent = ($cur | path dirname)
        if $parent == $cur { break }
        $cur = $parent
    }
    $d | path basename
}

# The server to queue for: what --choose answers, else the provider that will answer for a purpose, else the name itself.
def resolve-server [name: string, choose?: closure] {
    if $choose != null { return (do $choose) }
    if $name in (ai-purpose | get name) { (ai-purpose-session $name).name } else { $name }
}

# Stand in a server's line, and leave it.
def join-line [server: string, ticket: string, entry: string] {
    mkdir (wait-dir $server)
    $entry | save --raw (wait-dir $server | path join $ticket)
}
def leave-line [server: string, ticket: string] { ^rm -f -- (wait-dir $server | path join $ticket) }

# Is an AI_TURN marker believed? The holder of its server must have the same pid and start and be alive.
def marker-believed [marker: record] {
    let h = (read-holder $marker.server)
    $h != null and $h.pid == $marker.pid and $h.start == $marker.start and (process-start $h.pid) == $h.start
}

# Wait until it is this project's turn, run the job, pass the turn on, return the job's value.
# --project: the name of the project; default, the nearest .ai-project file at --dir or above, else the directory's name.
# --dir: the directory to start looking for .ai-project (default: current directory).
# --max-wait: after this long without a turn, remove your wait file and fail.
# --choose: a closure that returns the server's name, replacing purpose resolution.
# A `timeout` around a call counts the waiting too.
export def ai-turn [
    server: string
    job: closure
    --project: string
    --dir: path
    --max-wait: duration
    --choose: closure
] {
    let start_time = (date now)
    let pid = $nu.pid
    let start = (process-start $pid)
    let project = (find-project $project $dir)

    # Resolve the server (purpose or --choose)
    let asked = $server
    let server = (resolve-server $asked $choose)

    # Inside a turn: believe AI_TURN only when the holder of its server has the same pid and start and is alive
    let marker = (try { $env.AI_TURN | from nuon } catch { null })
    if $marker != null and (marker-believed $marker) {
        if $server == $marker.server {
            # the marker stays the holder's, so that a program this job starts is inside as well
            return (do $job)
        } else {
            error make --unspanned {msg: $"this job holds ($marker.server) and does not wait for ($server)"}
        }
    }

    # this job's place in every line it stands in: its name is the time it came, kept when it moves to another server
    let ticket = $"(date now | into int)-($pid)-(random chars --length 6).nuon"
    let entry = ({project: $project, pid: $pid, start: $start, time: (date now | format date '%Y-%m-%d %H:%M:%S')} | to nuon)
    mut at = $server
    try {
        mut said = false
        join-line $at $ticket $entry
        loop {
            let here = $at
            let h = (read-holder $here)
            # a dead holder is passed over: remove exactly the file you read, never the directory
            if $h != null and (process-start $h.pid) != $h.start {
                free-holder $h.file
                continue
            }
            if $h == null and (my-turn $here $ticket) {
                # a wait can be long: ask again which server answers, and move to the other line when it changed
                let now = (resolve-server $asked $choose)
                if $now != $here {
                    leave-line $here $ticket
                    join-line $now $ticket $entry
                    $at = $now
                    $said = false
                    continue
                }
                # the rename is atomic, so of two takers only one wins; then look once more, since a turn may have been
                # held and passed on between the look and the take
                if (take-holder $here $project $pid) {
                    if (my-turn $here $ticket) { break }
                    free-holder ((read-holder $here).file? | default '')
                }
            }
            if $max_wait != null and ((date now) - $start_time) > $max_wait {
                let who = (if $h == null { 'nobody holds it' } else { $"($h.by) holds it since ($h.time)" })
                error make --unspanned {msg: $"no turn on ($here) after ($max_wait): ($who)"}
            }
            # say it once: who holds the turn, and since when
            if not $said and $h != null {
                $said = true
                print -e $"($project) waits for the turn on ($here): ($h.by) holds it since ($h.time)"
            }
            sleep 200ms
        }
    } catch {|e|
        # also after Ctrl-C in a shell that lives on: a place left behind would stop everybody
        for d in (try { ls (turns-dir) | get name } catch { [] }) { leave-line ($d | path basename) $ticket }
        error make --unspanned {msg: $e.msg}
    }
    let cur_server = $at
    leave-line $cur_server $ticket

    # set AI_TURN for the job: a nuon string so child programs inherit it
    $env.AI_TURN = ({server: $cur_server, pid: $pid, start: $start, waited: ((date now) - $start_time)} | to nuon)
    let r = (try { {v: (do $job)} } catch {|e| {e: $e.msg} })
    # when you hold it: remove your wait file, write last, then remove your holder file, and pass the turn on
    write-last $cur_server $project
    free-holder ((read-holder $cur_server).file? | default '')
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
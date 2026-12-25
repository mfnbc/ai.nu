# The proposal tools' guards are tried in a temporary directory, the way tests/scratch.nu shows: nu tests/proposals.nu
# The tools register themselves in $env.AI_TOOLS when the module loads, so it must exist before `use`.
$env.AI_TOOLS = {}
use ../ai/data/tools/nushell.nu [stray-letters]
use std/assert

# The handler of one tool, as ai-code calls it: the tool's record in $env.AI_TOOLS.
def tool [name: string] {
    $env.AI_TOOLS? | get -o $name | get handler
}

def main [] {
    let root = (mktemp -d --suffix .ai-code-proposals-test)
    let p = ($root | path join project)
    mkdir $p
    $env.AI_CODE_DIR = $p
    $env.AI_CODE_SESSION = ""
    'anchor line' | save ($p | path join a.nu)
    # a Hebrew letter (lamed, U+05DC) and its Arabic look-alike (U+0644), written by code point, never by the letters
    let lamed = (char --integer 0x5DC)
    let lookalike = (char --integer 0x644)
    let edit = (tool propose_edit)
    let write = (tool propose_write)

    # 1. a refused look-alike: an Arabic letter stands in new_string and nowhere in the file
    let r1 = (do $edit {path: a.nu, old_string: 'anchor line', new_string: $"let x = '($lookalike)ell'", rationale: 'a look-alike'} null)
    assert ($r1 | str contains 'U+0644') 'the refusal names the code point'
    assert ($r1 | str contains 'Hebrew') 'the refusal says a Hebrew letter was probably meant'
    assert (not ($p | path join a.nu.proposed | path exists)) 'nothing was saved'

    # 2. a normal Hebrew edit passes: the letter stands in the file already, or is the Hebrew one
    let r2 = (do $edit {path: a.nu, old_string: 'anchor line', new_string: $"let x = '($lamed)ell'", rationale: 'a Hebrew letter'} null)
    assert ($r2 | str starts-with 'Proposal recorded') 'a Hebrew edit passes'
    assert (open --raw ($p | path join a.nu.proposed) | str contains $lamed) 'the Hebrew letter is in the proposal'

    # 3. an insertion sent twice lands once: new_string keeps the anchor, so the second send is refused
    'anchor line' | save -f ($p | path join a.nu.proposed)
    let again = {path: a.nu, old_string: 'anchor line', new_string: $"anchor line\nlet x = '($lamed)ell'", rationale: 'an insertion'}
    assert (do $edit $again null | str starts-with 'Proposal recorded') 'the first send lands'
    let r3 = (do $edit $again null)
    assert ($r3 | str starts-with 'Already applied') 'the second send is refused'
    assert ((open --raw ($p | path join a.nu.proposed) | lines | length) == 2) 'the insertion landed once'

    # 4. propose_write refuses a look-alike in a .nu file, and lets one through in another file
    let r4 = (do $write {path: 'b.nu', content: $"let y = '($lookalike)ell'", rationale: 'a look-alike'} null)
    assert ($r4 | str contains 'U+0644') 'propose_write refuses a look-alike in a .nu file'
    assert (not ($p | path join b.nu.proposed | path exists)) 'nothing was saved'
    let r5 = (do $write {path: 'c.txt', content: $"let y = '($lookalike)ell'", rationale: 'a look-alike in data'} null)
    assert ($r5 | str starts-with 'Proposal recorded') 'propose_write lets a look-alike through in a non-source file'

    # 5. the helper itself: only the letters of new that stand nowhere in old
    assert equal (stray-letters 'abc' $"a($lookalike)b") [$lookalike] 'stray-letters finds the look-alike'
    assert equal (stray-letters $"($lookalike)b" $"a($lookalike)c") [] 'a letter the file already holds is not stray'
    assert equal (stray-letters 'abc' 'def') [] 'no Arabic letters, nothing stray'

    # 6. patch_diff: a change, a new file whole, one path, and nothing proposed
    let q = ($root | path join patch)
    mkdir $q
    $env.AI_CODE_DIR = $q
    let patch = (tool patch_diff)
    assert ((do $patch {} null) =~ '(?i)no proposals') 'nothing proposed is a sentence, not an error'
    "one\ntwo\n" | save ($q | path join a.nu); "one\nTWO\n" | save ($q | path join a.nu.proposed)
    "fresh\n" | save ($q | path join b.nu.proposed)
    let all = (do $patch {} null)
    assert ($all =~ '(?m)^-two$' and $all =~ '(?m)^\+TWO$') 'the change is shown against the file, not against itself'
    assert ($all =~ '(?m)^\+fresh$') 'a new file is shown whole'
    assert (not ((do $patch {path: a.nu} null) =~ 'fresh')) 'path limits the diff'

    ^rm -rf -- $root
    print '6 tests passed'
}
# A proposal for a file behind an .ai-code-link is tried in the copy and never reaches the real file: nu tests/scratch.nu
use ../ai/data/tools/scratch.nu [proposal-scratch]
use std/assert

def main [] {
    # a model runs this from inside its own session, whose proposal list is not the one tried here
    $env.AI_CODE_SESSION = ''
    let root = (mktemp -d --suffix .ai-code-scratch-test)
    let p = ($root | path join project)
    mkdir ($p | path join library built deep)
    'real' | save ($p | path join library catalog.txt)
    'deep' | save ($p | path join library built deep x.txt)
    'other' | save ($p | path join library built y.txt)
    'library' | save ($p | path join .ai-code-link)
    'library' | save ($p | path join .ai-code-ignore)
    'proposed' | save ($p | path join library catalog.txt.proposed)
    'proposed deep' | save ($p | path join library built deep x.txt.proposed)
    'new' | save ($p | path join library built new.txt.proposed)
    let cache = ($root | path join cache)
    mkdir $cache
    # twice: the second copy is made over the first
    for i in 1..2 {
        let sc = (proposal-scratch $p test-links)
        let at = {|f| open --raw ($sc.path | path join library $f) }
        assert equal (open --raw ($p | path join library catalog.txt)) 'real' 'the real file is untouched'
        assert equal (open --raw ($p | path join library built deep x.txt)) 'deep' 'a real file two levels down is untouched'
        assert (not ($p | path join library built new.txt | path exists)) 'a new file is not created in the real directory'
        assert equal (do $at catalog.txt) 'proposed'
        assert equal (do $at built/deep/x.txt) 'proposed deep'
        assert equal (do $at built/new.txt) 'new'
        assert equal (do $at built/y.txt) 'other' 'the rest is still read through the links'
        if $i == 2 { ^rm -rf -- $sc.path }
    }
    ^rm -rf -- $root
    print passed
}

# The lint table and the parse fixes of nu-check, each with code it must report and code it must pass:
# nu tests/nu_lint.nu
$env.AI_TOOLS = {}
use ../ai/data/tools/nushell.nu [nu-check nu-lint]
use std/assert

const CASES = [
    [rule bad good];
    [list-pipeline 'let y = [$x | get a]' 'let y = [($x | get a)]']
    [list-pipeline 'f [ $r.items? | first ]' 'let c = [$x {|v| $v | first }]']
    [list-operator 'let u = [($l | str join) + $w.behind]' 'let u = [(($l | str join) + $w.behind)]']
    [list-operator '[$a + $b]' '[($a + $b) $c]']
    [range-minus-one '0..($n - 1) | each {|i| $i }' '0..<$n | each {|i| $i }']
    [range-minus-one 'for i in 0..(($rows | length) - 1) { }' 'for i in 10..($n - 1) { }']
    [str-case '$s | str downcase' '$s | str lowercase']
    [str-case '$s | str upcase' '$s | str uppercase']
    [has-command '$list | has $x' 'where ($list has $x)']
    [uniq-by-closure '$rows | uniq-by {|r| $r.a }' '$rows | uniq-by a b']
    [path-self 'def f [] { open (path self x.nuon) }' 'const X = (path self x.nuon)']
    [number-hex '$n | into string --radix 16' '$n | format number | get upperhex']
    [number-hex '$n | into string --hex' '$n | into string | str length']
    [msgpack-twice '$d | to msgpackz | save -f x.msgpackz' '$d | save -f x.msgpackz']
    [msgpack-twice '$d | to msgpack | save x.msgpack' '$d | to msgpack | save -f --raw x.bin']
]

def main [] {
    for c in $CASES {
        assert equal (nu-lint $c.bad | get name) [$c.rule] $"($c.rule) reports: ($c.bad)"
        assert equal (nu-lint $c.good) [] $"($c.rule) passes: ($c.good)"
        # what a comment or a string quotes is not code
        assert equal (nu-lint $"# ($c.bad)\nlet a = 1 # ($c.bad)") [] $"($c.rule) passes it in a comment"
        assert equal (nu-lint $"let s = r#'($c.bad)'#") [] $"($c.rule) passes it in a string"
    }

    # the line is the code's own, also after a string that spans lines
    assert equal (nu-lint "let s = 'one\ntwo'\n$s | str downcase" | get line) [3] 'the line number holds after a multi-line string'

    # nu-check: notes follow the verdict, which stays the parser's
    let noted = (nu-check "let x = [1 2]\nlet y = [$x | first]")
    assert ($noted | str starts-with 'OK') 'a finding is not a parse failure'
    assert ($noted | str contains 'note: line 2: ') 'the note names its line'
    assert ($noted | str contains 'let y = [$x | first]') 'the note quotes its line'
    assert equal (nu-check 'let x = [1 2]; $x | first') 'OK' 'clean code has no notes'

    # mistakes the parser reports, with the fix beside its message
    for c in [
        [code fix];
        ["mut x = null\n$x = 'a'" 'mut x: any = null']
        ['"a" | str pad-left 3' 'fill -a r']
        ['"a[b" | str replace "\[" ""' 'needs no escape']
        ['let x = {a: 1}; $x?' 'marks a step of a cell path']
    ] { assert (nu-check $c.code | str contains $c.fix) $"the fix goes with the error: ($c.code)" }
    # and those whose message says enough
    assert (nu-check "if true { 1 }\nelse { 2 }" | str contains 'else') 'else on a line of its own is reported'
    assert (nu-check 'if true { built }' | str contains '`built` is not a Nushell command') 'a bare word in a block is reported'
    assert (nu-check '[1] | first?' | str contains '`first?` is not') 'an invented command is reported'

    print $"passed: ($CASES | length) lint cases, the notes, the parse fixes"
}

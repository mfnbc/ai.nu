export def 'json-to-string' [json] {
    $json | to json -r | str replace --all '"' '\"'
}

export def block-edit [
    temp
    --context: record
] {
    let content = $in
    let d = mktemp -d -t $temp
    let tf = [$d ai.md] | path join
    $content | save -f $tf
    if ($context | is-not-empty) {
        $env.AI_EDITOR_CONTEXT = $context | upsert file $tf | to nuon
    }
    cd $d
    ^$env.EDITOR $tf
    let c = open $tf --raw
    rm -f $tf
    $c
}

export def render [vars: record] {
    let tmpl = $in
    let v = $tmpl
    | parse -r '(?<!{){{(?<v>[^{}]*?)}}(?!})'
    | get v
    | uniq

    $v
    | reduce -f $tmpl {|i, a|
        let k = $i | str trim
        let k = if ($k | is-empty) { '_' } else { $k }
        $a | str replace --all $"{{($i)}}" ($vars | get $k | to text)
    }
}

export def try_json [] {
    let i = $in
    if ($i | describe) == 'string' {
        # Each parser's success is tracked explicitly (`ok`), not inferred
        # from `is-not-empty` — a tool call with no/all-default arguments
        # legitimately parses to `{}`/`[]`/null, which `is-not-empty` reads
        # as "parse failed" and falls through, eventually returning the
        # literal string 'Deserialization failed' as if it were the parsed
        # arguments. Callers then do `$args.field?` on that string and crash
        # with "string doesn't support cell paths".
        for parser in [{|s| $s | from yaml} {|s| $s | from json} {|s| $s | from nuon}] {
            let r = (try { {ok: true, val: (do $parser $i)} } catch { {ok: false, val: null} })
            if $r.ok { return $r.val }
        }
        return 'Deserialization failed'
    } else {
        $i
    }
}

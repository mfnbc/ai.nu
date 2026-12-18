use sqlite.nu *
use common.nu *
use completion.nu *
use data.nu *

export def ai-session [--all(-a)] {
    data session
    | if $all { $in } else { $in | reject api_key }
}

export def ai-history-assistant [--num(-n):int = 1000 --sql] {
    data messages --sql=$sql $num
}

export def ai-history-do [tag?: string@cmpl-prompt --num(-n):int] {
    mut w = []
    if ($tag | is-empty) {
        $w ++= ["tag != ''"]
    } else {
        $w ++= [$"tag like (Q $tag '%')"]
    }
    if ($num | is-empty) {
        $w ++= [$"session_id = ($env.AI_SESSION)"]
    }
    let w = if ($w | is-empty) {
        ""
    } else {
        $"where ($w | str join ' and ')"
    }
    let n = if ($num | is-not-empty) {
        $"limit (Q $num)"
    } else {
        ""
    }
    sqlx $"select session_id, role, content, tool_calls, tag, created from messages ($w) order by created desc ($n)"
    | reverse
}

export def ai-history-scratch [search?:string --num(-n)=10] {
    let s = if ($search | is-empty) { '' } else { $"where content like '%($search)%'" }
    sqlx $"select id, type, args, model, content from scratch ($s) order by updated desc limit ($num)"
    | reverse
}

export def --env ai-config-env-prompts [name, defs] {
    let defs = $defs | upsert name $name
    $env.AI_PROMPTS = $env.AI_PROMPTS | merge deep {$name: $defs}
}

export def --env ai-config-env-tools [name, defs] {
    let defs = $defs | merge deep {schema: {name: $name}}
    $env.AI_TOOLS = $env.AI_TOOLS | merge deep {$name: $defs}
}

export def ai-config-upsert-provider [
    name?: string@cmpl-provider
    --delete
] {
    let input = $in
    if ($name | is-empty) {
        $input | default {}
    } else {
        sqlx $"select * from provider where name = (Q $name)" | get -o 0
    }
    | upsert-provider --delete=$delete --action {|config|
        let o = $in
        if ($input | is-not-empty) {
            $o
        } else {
            $o
            | to yaml
            | $"# ($config.pk | str join ', ') is the primary key, do not modify it\n($in)"
            | block-edit $"upsert-provider-XXXXXX.yaml"
            | from yaml
        }
    }
}

export def ai-config-upsert-prompt [
    name?: string@cmpl-prompt
    --delete
] {
    let input = $in
    if ($name | is-empty) {
        $input | default {}
    } else {
        sqlx $"select * from prompt where name = (Q $name)" | get -o 0
    }
    | upsert-prompt --delete=$delete --action {|config|
        let o = $in
        if ($input | is-not-empty) {
            $o
        } else {
            $o
            | to yaml
            | $"# ($config.pk| str join ', ') is the primary key, do not modify it\n($in)"
            | block-edit $"upsert-config-XXXXXX.yaml"
            | from yaml
        }
    }
}

export def ai-config-upsert-model [
    name?: string@cmpl-models
    --delete
] {
    let input = $in
    if ($name | is-empty) {
        $input | default {}
    } else {
        sqlx $"select * from model where name = (Q $name)" | get -o 0 | default {}
    }
    | upsert-model --delete=$delete --action {|config|
        let o = $in
        if ($input | is-not-empty) {
            $o
        } else {
            $o
            | to yaml
            | $"# ($config.pk| str join ', ') is the primary key, do not modify it\n($in)"
            | block-edit $"upsert-model-XXXXXX.yaml"
            | from yaml
        }
    }
}

export def ai-config-alloc-tools [
    name: string@cmpl-prompt
    --tools(-t): list<string>@cmpl-tools
    --purge(-p)
] {
    if $purge {
        sqlx $"delete from prompt_tools where prompt = (Q $name) returning tool;"
        | get tool
    } else {
        {
            $name: $tools
        }
        | insert-prompt-tools
    }
}

export def ai-switch-temperature [
    o: string@cmpl-temperature
    --global(-g)
] {
    if $global {
        sqlx $"update provider set temp_default = '($o)'
            where name = \(select provider from sessions where id = ($env.AI_SESSION)\)"
    }
    sqlx $"update sessions set temperature = '($o)'
        where id = ($env.AI_SESSION)"
    ai-session
}

export def ai-switch-provider [
    provider: string@cmpl-provider
    model?: string@cmpl-models-pos
    --global(-g)
] {
    if $global {
        let tx = $"BEGIN;
            update provider set active = 0;
            update provider set active = 1 where name = '($provider)';
            COMMIT;"
        sqlx $"update provider set active = 0;"
        sqlx $"update provider set active = 1 where name = (Q $provider);"
    }
    sqlx $"update sessions set provider = (Q $provider),
        model = \(select model_default from provider where name = (Q $provider)\)
        where id = ($env.AI_SESSION)"
    if ($model | is-not-empty) {
        ai-switch-model --global=$global $model
    }
    ai-session
}

export def ai-switch-model [
    model: string@cmpl-models
    --global(-g)
] {
    if $global {
        sqlx $"update provider set model_default = (Q $model)
            where name = \(select provider from sessions where id = ($env.AI_SESSION)\)"
    }
    sqlx $"update sessions set model = (Q $model)
        where id = ($env.AI_SESSION)"
    ai-session
}



# The purposes: what each model is for, with its provider and model (the provider's address is not shown).
export def ai-purpose [] {
    sqlx 'select u.name, u.provider, p.fallback, u.model, u.temperature, u.max_tokens, u.description,
        m.has_thinking, m.can_disable, m.reasoning_effort
        from purpose as u left join model as m on m.name = u.model
        left join provider as p on p.name = u.provider order by u.name'
}

export def ai-config-upsert-purpose [
    name?: string@cmpl-purpose
    --delete
] {
    let input = $in
    if ($name | is-empty) {
        $input | default {}
    } else {
        sqlx $"select * from purpose where name = (Q $name)" | get -o 0 | default {name: $name}
    }
    | upsert-purpose --delete=$delete --action {|config|
        let o = $in
        if ($input | is-not-empty) {
            $o
        } else {
            $o
            | to yaml
            | $"# ($config.pk | str join ', ') is the primary key, do not modify it\n($in)"
            | block-edit $"upsert-purpose-XXXXXX.yaml"
            | from yaml
        }
    }
}

# Point this session (and with --global the provider's default) at a purpose's provider, model and temperature.
export def ai-switch-purpose [
    name: string@cmpl-purpose
    --global(-g)
] {
    let r = sqlx $"select * from purpose where name = (Q $name)" | get -o 0
    if ($r | is-empty) { error make {msg: $"no purpose named ($name)"} }
    ai-switch-provider --global=$global $r.provider $r.model | ignore
    ai-switch-temperature --global=$global ($r.temperature | into string)
}

# A purpose's session record, for a script's own requests (ai-req, ai-send -s).
export def ai-purpose-session [name: string@cmpl-purpose] {
    session -u $name
}

# What each provider's server serves now (its /models), against ai.nu's tables: per model, whether the server has it
# loaded, whether the model table knows it, and the purposes that use it; a purpose whose model the server no longer
# lists comes back as `missing`, an unreachable server as `unreachable`. --apply adds the served models the model table
# lacks (capabilities at their defaults, to be set with ai-config-upsert-model) and drops the rows of models no server
# serves that no purpose uses.
export def ai-discover [
    provider?: string@cmpl-provider
    --apply
] {
    let providers = sqlx 'select name, baseurl, api_key from provider'
        | where {|p| ($provider | is-empty) or $p.name == $provider }
    let known = sqlx 'select name from model' | get name
    let purposes = sqlx 'select name, provider, model from purpose'
    let served = $providers | par-each {|p|
        let headers = if ($p.api_key | is-empty) or $p.api_key == 'none' { {} } else { {Authorization: $"Bearer ($p.api_key)"} }
        # an OpenAI-style list ({data: [{id}]}), or a System One server's ({models: [{name}]}, CLM)
        let r = try { http get -H $headers -m 10sec $"($p.baseurl)/models" | if 'data' in ($in | columns) { get data } else { get models | each {|m| $m | insert id $m.name } } } catch { null }
        if $r == null {
            [{provider: $p.name, model: '', status: unreachable, known: false, purposes: []}]
        } else {
            $r | each {|m| {provider: $p.name, model: $m.id, status: ($m.status?.value? | default served),
                known: ($m.id in $known),
                purposes: ($purposes | where provider == $p.name and model == $m.id | get name)} }
        }
    } | flatten | sort-by provider model
    let reached = $served | where status != unreachable | get provider | uniq
    let missing = $purposes
        | where {|u| $u.provider in $reached and ($served | where provider == $u.provider and model == $u.model | is-empty) }
        | each {|u| {provider: $u.provider, model: $u.model, status: missing, known: ($u.model in $known), purposes: [$u.name]} }
    if $apply {
        $served | where {|x| $x.model != '' and not $x.known } | get model | uniq | each {|m| {name: $m} | upsert-model --action {|_| $in } } | ignore
        # a stale row: no reached server serves it and no purpose names it (only when every provider was asked)
        if ($provider | is-empty) {
            let live = $served | get model | append ($purposes | get model)
            $known | where {|m| $m not-in $live } | each {|m| sqlx $"delete from model where name = (Q $m)" } | ignore
        }
    }
    $served | append $missing
}

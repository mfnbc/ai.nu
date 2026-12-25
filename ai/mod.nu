export-env {
    use integration/ollama.nu *
    use call.nu *
    use function.nu *
    use data/tools/os.nu
    use data/tools/web.nu
    use data/tools/git.nu
    use data/tools/programming.nu
    use data/tools/clipboard.nu
    use data/tools/nushell.nu
    use data/tools/rust.nu
    use data/tools/godot.nu
    use data/tools/project.nu
    use data/tools/board.nu
    $env.AI_CONFIG = {
        # the longest a request may take before it fails (and can be retried) rather than hang
        request_timeout: 15min
        finish_reason: {
            enable: true
            color: xterm_grey30
        }
        reasoning_content: {
            color: grey
            delimiter: $'(char newline)------(char newline)'
        }
        tool_calls: grey
        template_calls: xterm_fuchsia
        message_limit: 20
        permitted-write: ~/Downloads
    }
    use data/assistant/supervisor
}

export def --env hook-ai-assistant [] {
    $env.config.hooks.pre_execution ++= [
        { || $env.CURRENT_INPUT = (commandline) }
    ]

    if ($env.config.hooks.command_not_found | is-empty) {
        $env.config.hooks.command_not_found = []
    }

    $env.config.hooks.command_not_found ++= [{ |cmd|
        ai-assistant $env.CURRENT_INPUT
        ""
    }]
}

export use call.nu *
export use shortcut.nu *
export use contract.nu *
export use rag.nu *
export use corpora.nu [ai-rag-nushell ai-rag-nu-plugin ai-rag-godot ai-standards-dir ai-standards-update]
export use code.nu *
export use board.nu *
export use turn.nu *
export use work.nu *
export use decide.nu *

export use integration/ollama.nu *
export use integration/local.nu *
export use integration/audio.nu *

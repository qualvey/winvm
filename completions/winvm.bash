# bash completion for winvm
# Install: sudo cp completions/winvm.bash /usr/share/bash-completion/completions/winvm
#     or: mkdir -p ~/.local/share/bash-completion/completions && cp completions/winvm.bash ~/.local/share/bash-completion/completions/winvm
#     or: eval "$(winvm completion bash)"
# Usage: winvm <Tab>

_winvm_instances() {
    local base="${WINVM_DIR:-$HOME/.local/share/winvm}/instances"
    if [[ -d "$base" ]]; then
        local f
        for f in "$base"/*/meta.env; do
            [[ -f "$f" ]] || continue
            basename "$(dirname "$f")"
        done
    fi
}

_winvm_completion() {
    local cur prev words cword
    if declare -F _init_completion >/dev/null 2>&1; then
        _init_completion -n : || return
    else
        cur="${COMP_WORDS[COMP_CWORD]}"
        prev="${COMP_WORDS[COMP_CWORD-1]}"
        words=("${COMP_WORDS[@]}")
        cword=$COMP_CWORD
    fi

    local cmds="create snapshot clone master list launch add-user stop status remove set-mode resize edit rules completion help"
    local modes="nat bridge lan"

    # complete first argument: command
    if (( cword == 1 )); then
        COMPREPLY=( $(compgen -W "$cmds" -- "$cur") )
        return
    fi

    local cmd="${words[1]}"

    # completion subcommand second level
    if [[ "$cmd" == "completion" ]]; then
        if (( cword == 2 )); then
            COMPREPLY=( $(compgen -W "bash zsh fish" -- "$cur") )
        fi
        return
    fi

    if [[ "$cmd" == "edit" ]]; then
        if (( cword == 2 )); then
            COMPREPLY=( $(compgen -W "meta" -- "$cur") )
            # also allow instance name directly (compat: winvm edit <name>)
            local insts
            insts=$(_winvm_instances)
            COMPREPLY+=( $(compgen -W "$insts" -- "$cur") )
            return
        fi
        if (( cword == 3 )) && [[ "${words[2]}" == "meta" ]]; then
            COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
            return
        fi
        return
    fi

    case "$cmd" in
        create)
            # create <name> [--nat|--bridge|--lan]
            if [[ "$cur" == -* ]]; then
                COMPREPLY=( $(compgen -W "--nat --bridge --lan" -- "$cur") )
            elif (( cword == 2 )); then
                # new name, also suggest existing for reconfig
                COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
            else
                COMPREPLY=( $(compgen -W "--nat --bridge --lan" -- "$cur") )
            fi
            ;;
        clone)
            # clone <name> [--nat|--bridge|--lan]
            if [[ "$cur" == -* ]]; then
                COMPREPLY=( $(compgen -W "--nat --bridge --lan" -- "$cur") )
            elif (( cword == 2 )); then
                # clone creates new name, no completion
                COMPREPLY=()
            else
                COMPREPLY=( $(compgen -W "--nat --bridge --lan" -- "$cur") )
            fi
            ;;
        launch)
            # launch <name> [--clean] [--keep-alive] [--nat|--bridge|--lan] [--user ...] [--password ...]
            if (( cword == 2 )); then
                COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
                return
            fi
            case "$prev" in
                --user|-u) COMPREPLY=(); return ;;
                --password|-p) COMPREPLY=(); return ;;
            esac
            if [[ "$cur" == -* ]]; then
                COMPREPLY=( $(compgen -W "--clean --keep-alive -k --nat --bridge --lan --user -u --password -p" -- "$cur") )
            fi
            ;;
        add-user|user-add)
            # add-user <instance> <user>[:password] [--admin] [--as ...] [--password ...]
            if (( cword == 2 )); then
                COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
                return
            fi
            case "$prev" in
                --as|-A) COMPREPLY=(); return ;;
                --password|-p|--as-pass) COMPREPLY=(); return ;;
            esac
            if [[ "$cur" == -* ]]; then
                COMPREPLY=( $(compgen -W "--admin --as --as-pass --password -p" -- "$cur") )
            fi
            ;;
        set-mode)
            if (( cword == 2 )); then
                COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
            elif (( cword == 3 )); then
                COMPREPLY=( $(compgen -W "$modes" -- "$cur") )
            fi
            ;;
        resize)
            if (( cword == 2 )); then
                COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
            elif (( cword == 3 )); then
                COMPREPLY=( $(compgen -W "32G 64G 96G 128G 192G 256G +32G +64G" -- "$cur") )
            fi
            ;;
        snapshot|stop|status|remove)
            if (( cword == 2 )); then
                COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
            fi
            ;;
        list|master|rules|help)
            COMPREPLY=()
            ;;
        *)
            # unknown command, fallback to instances
            COMPREPLY=( $(compgen -W "$(_winvm_instances)" -- "$cur") )
            ;;
    esac
}

complete -F _winvm_completion winvm

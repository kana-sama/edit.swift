# Invoked by the first login prompt, after the user's startup files.
source "$EDIT_SHELL_RESOURCES/integration.sh"
export -n PROMPT_COMMAND
__edit_last_history=
__edit_waiting=
__edit_read_history() {
    local HISTTIMEFORMAT=
    __edit_history=$(builtin history 1)
    [[ $__edit_history =~ ^[[:space:]]*([0-9]+)[*[:space:]][[:space:]](.*)$ ]]
}
__edit_bash_prompt() {
    __edit_read_history && __edit_last_history=${BASH_REMATCH[1]}
    __edit_waiting=1
    __edit_prompt
}
__edit_before_command() {
    [[ -n $__edit_waiting && $BASH_COMMAND != __edit_bash_prompt ]] || return 0
    __edit_waiting=
    local line=
    if __edit_read_history && [[ ${BASH_REMATCH[1]} != "$__edit_last_history" ]]; then
        line=${BASH_REMATCH[2]}
    fi
    __edit_report C "$PWD" "$line"
}
__edit_go_to_project() { builtin cd -- "$__edit_project" && __edit_bash_prompt; }

# Preserve a debugger's existing command trap.
__edit_bootstrap='source "$EDIT_SHELL_RESOURCES/bash.sh"'
if [[ -z $(trap -p DEBUG) ]]; then
    # Apple's Bash 3.2 accepts only one- or two-byte bind -x sequences.
    bind -x '"\C-x\C-]":__edit_go_to_project'
    PROMPT_COMMAND=${PROMPT_COMMAND/"$__edit_bootstrap"/__edit_bash_prompt}
    unset __edit_bootstrap
    trap '__edit_before_command' DEBUG
    __edit_bash_prompt
else
    PROMPT_COMMAND=${PROMPT_COMMAND/"$__edit_bootstrap"/:}
    unset __edit_bootstrap
fi

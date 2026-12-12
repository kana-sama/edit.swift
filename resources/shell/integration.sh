# Loaded once by the interactive login shell. Keep the session token out of child environments.
__edit_token=$EDIT_SHELL_TOKEN
__edit_project=$EDIT_SHELL_PROJECT
unset EDIT_SHELL_TOKEN EDIT_SHELL_PROJECT EDIT_SHELL_RESOURCES
__edit_report() {
    local event=$1 value fields=
    shift
    for value in "$@"; do
        value=${value//\%/%25}
        value=${value//;/%3B}
        value=${value//$'\a'/%07}
        value=${value//$'\e'/%1B}
        value=${value//$'\r'/%0D}
        value=${value//$'\n'/%0A}
        fields="$fields;$value"
    done
    builtin printf '\033]133;Edit;%s;%s%s\007' "$__edit_token" "$event" "$fields" > /dev/tty
}
__edit_prompt() { __edit_report P "$PWD"; }
__edit_replay() {
    local directory command
    directory=$(builtin printf '%s' "$1" | /usr/bin/base64 -D && builtin printf .) || return
    builtin cd -- "${directory%.}" || return
    command=$(builtin printf '%s' "$2" | /usr/bin/base64 -D && builtin printf .) || return
    builtin eval "${command%.}"
}

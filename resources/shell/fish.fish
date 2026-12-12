set -g __edit_token $EDIT_SHELL_TOKEN
set -g __edit_project "$EDIT_SHELL_PROJECT"
set -e EDIT_SHELL_TOKEN EDIT_SHELL_PROJECT EDIT_SHELL_RESOURCES

function __edit_prompt --on-event fish_prompt
    printf '\e]133;Edit;%s;P;%s\a' "$__edit_token" (string escape --style=url -- "$PWD") >/dev/tty
end
function __edit_preexec --on-event fish_preexec
    printf '\e]133;Edit;%s;C;%s;%s\a' "$__edit_token" (string escape --style=url -- "$PWD") (string escape --style=url -- "$argv[1]") >/dev/tty
end
function __edit_replay
    set -l directory (printf '%s' "$argv[1]" | /usr/bin/base64 -D | string collect --no-trim-newlines)
    builtin cd -- "$directory"; or return
    set -l command (printf '%s' "$argv[2]" | /usr/bin/base64 -D | string collect --no-trim-newlines)
    eval "$command"
end
function __edit_go_to_project
    builtin cd -- "$__edit_project"; and __edit_prompt
    commandline -f repaint
end
bind \cx\c] __edit_go_to_project
if contains -- insert (bind --list-modes)
    bind -M insert \cx\c] __edit_go_to_project
end

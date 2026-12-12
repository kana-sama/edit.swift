# Return subsequent startup files to the user's own ZDOTDIR.
if (( ${+EDIT_ORIGINAL_ZDOTDIR} )); then
    export ZDOTDIR=$EDIT_ORIGINAL_ZDOTDIR
    unset EDIT_ORIGINAL_ZDOTDIR
else
    unset ZDOTDIR
fi
source "$EDIT_SHELL_RESOURCES/integration.sh"
if [[ -r ${ZDOTDIR-$HOME}/.zshenv ]]; then source "${ZDOTDIR-$HOME}/.zshenv"; fi

__edit_preexec() { __edit_report C "$PWD" "$1"; }
__edit_go_to_project() {
    builtin cd -- "$__edit_project" && __edit_prompt
    zle reset-prompt
}
__edit_setup() {
    zle -N __edit_go_to_project
    bindkey -M emacs '^X^]' __edit_go_to_project
    bindkey -M viins '^X^]' __edit_go_to_project
    bindkey -M vicmd '^X^]' __edit_go_to_project
    add-zsh-hook -d precmd __edit_setup
}
autoload -Uz add-zsh-hook
add-zsh-hook precmd __edit_setup
add-zsh-hook precmd __edit_prompt
add-zsh-hook preexec __edit_preexec

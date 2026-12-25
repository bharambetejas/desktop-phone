[[ $- != *i* ]] && return
HISTCONTROL=ignoreboth; HISTSIZE=5000; shopt -s histappend checkwinsize
PS1='\[\e[1;32m\]\u@\h\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\$ '
alias ls='ls --color=auto' ll='ls -lh' grep='grep --color=auto'
. /usr/share/bash-completion/bash_completion
export PATH="$HOME/.local/bin:$PATH" npm_config_prefix="$HOME/.local"
# Claude Code's bundled ripgrep is 64-bit; use Debian's.
export USE_BUILTIN_RIPGREP=0 DISABLE_AUTOUPDATER=1

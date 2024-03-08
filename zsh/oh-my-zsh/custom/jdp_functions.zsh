# Use /usr/example/bin/git when on Linux and it is available
if [[ ${OS} = linux ]] && [[ -x /usr/example/bin/git ]]; then
    function git() {
        /usr/example/bin/git "$@"
    }
fi

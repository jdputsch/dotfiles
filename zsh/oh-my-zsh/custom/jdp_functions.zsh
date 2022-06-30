# Use /usr/example/bin/git when on Linux and it is available
function git() {
    if [[ ${OS} = linux ]]\
       && [[ -x /usr/example/bin/git ]]; then
        /usr/example/bin/git "$@"
    else
        /usr/bin/env git "$@"
    fi
}

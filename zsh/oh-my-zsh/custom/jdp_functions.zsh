# Use /usr/example/bin/git when on Linux and it is available
if [[ ${OS} = linux ]] && [[ -x /usr/example/bin/git ]]; then
    function git() {
        /usr/example/bin/git "$@"
    }
fi

# Shutdown shared ssh connections (controlmasters)
function stop_ssh_cms() {
    for f in $HOME/.ssh/controlmasters/*; do
        host=${${f##*/}%:22}
        ssh -O exit $host 
    done
done

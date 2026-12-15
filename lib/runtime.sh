# Local to the server. Never adopt containers by name, or remove persistent data.
state=${XDG_STATE_HOME:-$HOME/.local/state}/relay
readonly state
declare -A ids=() phases=() desired=()
declare -a units=() created=() started=()
builddir=''

require() { command -v "$1" >/dev/null || fail "$1 is required on the server"; }

lock_state() {
    [[ $state == /* && $state != *','* && ! -L $state ]] || fail 'invalid state directory'
    mkdir -p -- "$state"
    [[ -O $state && $(stat -c %a "$state") == 700 ]] || fail 'relay state must be private (0700) and owned by this user'
    exec 9>"$state/.lock"
    flock -n 9 || fail 'another operation is running'
}

cleanup() {
    local rc=$? i
    trap - EXIT INT TERM
    set +e
    if ((rc)); then
        for ((i=${#created[@]}-1;i>=0;i--)); do docker rm -f "${created[i]}" >/dev/null; done
        for ((i=${#started[@]}-1;i>=0;i--)); do docker stop "${started[i]}" >/dev/null; done
    fi
    [[ -z $builddir ]] || rm -rf -- "$builddir"
    exit "$rc"
}

register() {
    local name=$1 hash
    shift
    units+=("$name")
    hash=$(printf '%s\0' "$state" "$name" "$@" | sha256sum)
    desired[$name]=${hash%% *}
}

inspect_units() {
    local name result id owner digest phase
    for name in "${units[@]}"; do
        result=$(docker container ls --all --no-trunc --filter "name=^/relay-$name\$" \
            --format '{{.ID}} {{.Label "relay.owner"}} {{.Label "relay.spec"}} {{.State}}')
        if [[ -z $result ]]; then phases[$name]=absent; continue; fi
        read -r id owner digest phase <<<"$result"
        [[ $id =~ ^[0-9a-f]{64}$ && $owner == "${instance:-none}" && -n $instance ]] || fail "relay-$name exists but is not ours"
        if [[ $action != down && $digest != "${desired[$name]}" ]]; then
            fail "relay-$name configuration changed; review and use down --yes with the old profile before recreating"
        fi
        ids[$name]=$id phases[$name]=$phase
    done
}

launch() {
    local name=$1 id
    shift
    if [[ -z ${ids[$name]:-} ]]; then
        id=$(docker create --name "relay-$name" --label "relay.owner=$instance" --label "relay.spec=${desired[$name]}" \
            --security-opt no-new-privileges --restart unless-stopped --log-driver local --log-opt max-size=5m --log-opt max-file=2 "$@")
        [[ $id =~ ^[0-9a-f]{64}$ ]] || fail 'invalid container ID'
        created+=("$id"); ids[$name]=$id
    elif [[ ${phases[$name]} == running ]]; then
        return 0
    else
        id=${ids[$name]}; started+=("$id")
    fi
    docker start "$id" >/dev/null
}

listeners() { ss -H -l -n "-$1" "sport = :$2"; }

free_ports() {
    local unit=$1 port found
    shift
    [[ ${phases[$unit]} != running ]] || return 0
    for port in "$@"; do
        found=$(listeners "${port%:*}" "${port#*:}")
        [[ -z $found ]] || fail "$port already in use; refusing to replace the listener"
    done
}

wait_for() {
    local description=$1 n
    shift
    for ((n=0;n<30;n++)); do
        if "$@"; then return 0; fi
        sleep 1
    done
    fail "not ready: $description"
}

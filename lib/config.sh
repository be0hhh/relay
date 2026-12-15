# This file parses data, not shell instructions.
declare -A cfg=(
    [RUSTDESK]=observe [RUSTDESK_HOST]='' [RUSTDESK_IMAGE]=rustdesk/rustdesk-server:1.1.14
    [ORCA]=off [ORCA_RUNTIME]=docker [ORCA_ORIGIN]='' [ORCA_ISSUER]='' [ORCA_JWKS]='' [ORCA_PORT]=16768
    [ORCA_TLS]=external [ORCA_IMAGE]='' [CADDY_IMAGE]=caddy:2.10.2-alpine
)

valid_host() {
    local name=$1 label
    local -a labels
    [[ ${#name} -le 253 && $name =~ ^[a-z0-9.-]+\.[a-z][a-z0-9-]+$ ]] || return 1
    IFS=. read -ra labels <<<"$name"
    for label in "${labels[@]}"; do
        [[ $label =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || return 1
    done
}

valid_url() {
    local origin=${1#https://} authority port
    [[ $1 == https://* ]] || return 1
    authority=${origin%%/*}
    valid_host "${authority%%:*}" || return 1
    if [[ $authority == *:* ]]; then
        port=${authority#*:}
        [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 && $port != 443 ]] || return 1
    fi
    [[ $origin == "$authority" || ( $2 == path && ${origin#*/} =~ ^[a-zA-Z0-9_./~-]+$ ) ]]
}

read_config() {
    local line key value n=0
    local -A seen=()
    [[ -f $1 && -r $1 ]] || fail 'config not found; copy example.conf or use --config FILE'
    while IFS= read -r line || [[ -n $line ]]; do
        ((++n)); line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
        [[ $line =~ ^([A-Z][A-Z0-9_]*)=([a-zA-Z0-9_:./@~-]*)$ ]] || fail "invalid key=value on line $n"
        key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
        [[ -v cfg[$key] && ! -v seen[$key] ]] || fail "unknown or duplicate key on line $n"
        seen[$key]=1 cfg[$key]=$value
    done < "$1"
    case ${cfg[RUSTDESK]} in
        managed) valid_host "${cfg[RUSTDESK_HOST]}" || valid_ipv4 "${cfg[RUSTDESK_HOST]}" || fail 'set RUSTDESK_HOST to a DNS name or IPv4 address';;
        observe|off) ;;
        *) fail 'RUSTDESK must be off, observe or managed';;
    esac
    case ${cfg[ORCA]} in
        managed)
            valid_url "${cfg[ORCA_ORIGIN]}" origin || fail 'ORCA_ORIGIN must be https://host[:port] without a path'
            valid_url "${cfg[ORCA_ISSUER]}" origin || fail 'ORCA_ISSUER must be an HTTPS origin'
            valid_url "${cfg[ORCA_JWKS]}" path || fail 'ORCA_JWKS must be an HTTPS URL'
            [[ ${cfg[ORCA_PORT]} =~ ^[1-9][0-9]{3,4}$ && ${cfg[ORCA_PORT]} -ge 1024 && ${cfg[ORCA_PORT]} -le 65535 ]] || fail 'invalid ORCA_PORT'
            case ${cfg[ORCA_TLS]} in
                managed) [[ ${cfg[ORCA_ORIGIN]#https://} != *:* ]] || fail 'managed TLS requires standard HTTPS port';;
                external) ;;
                *) fail 'ORCA_TLS must be managed or external';;
            esac
            if [[ ${cfg[RUSTDESK]} != off && ${cfg[ORCA_PORT]} =~ ^2111[5-9]$ ]]; then fail 'Orca port conflicts with RustDesk'; fi;;
        off) ;;
        *) fail 'ORCA must be managed or off';;
    esac
    case ${cfg[ORCA_RUNTIME]} in
        systemd) [[ ${cfg[ORCA]} == managed && ${cfg[ORCA_TLS]} == external && ${cfg[RUSTDESK]} != managed && -z ${cfg[ORCA_IMAGE]} ]] || fail "systemd requires Orca, external TLS, no Docker images and no managed RustDesk";;
        docker) ;;
        *) fail "ORCA_RUNTIME must be docker or systemd";;
    esac
    if [[ $action == up ]]; then
        if [[ ${cfg[RUSTDESK]} == managed ]]; then reject_example "${cfg[RUSTDESK_HOST]}"; fi
        if [[ ${cfg[ORCA]} == managed ]]; then
            for key in ORCA_ORIGIN ORCA_JWKS ORCA_ISSUER; do reject_example "${cfg[$key]#https://}"; done
        fi
    fi
    for key in ORCA_IMAGE RUSTDESK_IMAGE CADDY_IMAGE; do
        [[ $key == ORCA_IMAGE && -z ${cfg[$key]} ]] && continue
        [[ ${cfg[$key]} =~ ^[a-z0-9][a-z0-9./_-]*(:[0-9][a-zA-Z0-9._-]*|@sha256:[a-f0-9]{64})$ ]] || fail "pin $key to a version or sha256 digest"
    done
}

reject_example() {
    local host=${1%%/*}
    case .${host%%:*} in
        *.example.org|*.example.com|*.example.net|*.invalid|*.example)
            fail 'replace all example endpoints for enabled services before up';;
    esac
}

valid_ipv4() {
    local part
    local -a octets
    [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS=. read -ra octets <<<"$1"
    for part in "${octets[@]}"; do
        [[ $part != 0?* && $part -le 255 ]] || return 1
    done
}

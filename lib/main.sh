plan() {
    case ${cfg[RUSTDESK]} in
        observe) echo 'RustDesk: observe existing TCP 21115–21117, UDP 21116; no changes';;
        managed) printf 'RustDesk: manage hbbs + hbbr (%s); TCP 21115–21119, UDP 21116\n' "${cfg[RUSTDESK_HOST]}";;
        off) echo 'RustDesk: not selected';;
    esac
    if [[ ${cfg[ORCA]} == managed ]]; then
        printf 'Orca: %s -> 127.0.0.1:%s, combined, TLS=%s\n' "${cfg[ORCA_ORIGIN]}" "${cfg[ORCA_PORT]}" "${cfg[ORCA_TLS]}"
        if [[ ${cfg[ORCA_RUNTIME]} == systemd ]]; then
            echo "Orca systemd: $orca_revision; restricted to a single account and host"
        else
            printf "Orca image: %s; requires compatible issuer, JWKS and relay.use\n" "$orca_image"
        fi
        if [[ ${cfg[ORCA_TLS]} == managed ]]; then echo 'Caddy: dedicated TCP 80/443 required'; fi
    else
        echo 'Orca: not selected'
    fi
    echo 'No edits to VPN, SSH, reverse proxy or host firewall config.'
}

client() {
    if [[ ${cfg[ORCA]} == managed ]]; then
        printf 'Desktop: ORCA_RELAY_URL=%s\n' "${cfg[ORCA_ORIGIN]}"
        echo 'Keep the original login/token endpoint. Restart Orca, enable mobile relay and pair by QR.'
    fi
    if [[ ${cfg[RUSTDESK]} == managed ]]; then
        printf 'RustDesk ID: %s:21116\nRustDesk relay: %s:21117\n' "${cfg[RUSTDESK_HOST]}" "${cfg[RUSTDESK_HOST]}"
        echo 'Use the public key from status.'
    elif [[ ${cfg[RUSTDESK]} == observe ]]; then
        echo 'Keep the existing RustDesk settings.'
    fi
}

report() {
    local unit rc=0
    for unit in "${units[@]}"; do
        printf 'relay-%s: %s\n' "$unit" "${phases[$unit]}"
        [[ ${phases[$unit]} == running ]] || rc=1
    done
    if [[ ${cfg[RUSTDESK]} != off ]]; then
        if rustdesk_listening; then
            echo 'RustDesk: expected sockets present (not an end-to-end session test)'
        else
            echo 'RustDesk: expected sockets missing' >&2; rc=1
        fi
        if [[ ${cfg[RUSTDESK]} == managed ]] && rustdesk_keys; then
            printf 'RustDesk public key: %s\n' "$(<"$state/rustdesk/id_ed25519.pub")"
        fi
    fi
    return "$rc"
}

main() {
    local i unit
    case $action in
        plan) plan; return;;
        client) client; return;;
        caddy) [[ ${cfg[ORCA]} == managed ]] || fail 'enable ORCA first'; orca_caddy; return;;
    esac
    if [[ ${cfg[ORCA_RUNTIME]} == systemd ]]; then native_service; return; fi
    if [[ ${cfg[RUSTDESK]} == managed ]]; then rustdesk_register; fi
    if [[ ${cfg[ORCA]} == managed ]]; then orca_register; fi
    if [[ $action != down ]]; then require ss; fi
    if ((${#units[@]}==0)); then
        [[ ${cfg[RUSTDESK]} == observe && $action != down ]] || fail 'no managed services selected'
        report; return
    fi
    require docker
    # The state directory and socket checks must be on the Docker host itself.
    unset DOCKER_CONTEXT
    export DOCKER_HOST=unix:///var/run/docker.sock
    if [[ $action == up || $action == down ]]; then
        require flock
        lock_state
    fi
    instance=''
    if [[ -f $state/owner ]]; then
        instance=$(<"$state/owner")
        [[ $instance =~ ^[0-9a-f]{32}$ ]] || fail 'invalid owner marker'
    fi
    inspect_units
    case $action in
        status|verify)
            report
            if [[ $action == verify && ${cfg[ORCA]} == managed ]]; then orca_verify; fi
            return;;
        down)
            for ((i=${#units[@]}-1;i>=0;i--)); do
                unit=${units[i]}
                if [[ -n ${ids[$unit]:-} ]]; then
                    docker stop "${ids[$unit]}" >/dev/null
                    docker rm "${ids[$unit]}" >/dev/null
                fi
            done
            echo 'Selected managed containers removed; persistent state kept.'; return;;
    esac
    require openssl
    if [[ ${cfg[RUSTDESK]} == observe ]]; then
        rustdesk_listening || fail 'existing RustDesk not confirmed; review its ports before deploying'
    elif [[ ${cfg[RUSTDESK]} == managed ]]; then
        rustdesk_preflight
    fi
    if [[ ${cfg[ORCA]} == managed ]]; then orca_preflight; fi
    if [[ -z $instance ]]; then
        instance=$(openssl rand -hex 16)
        printf '%s\n' "$instance" > "$state/owner"
    fi
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if [[ ${cfg[ORCA]} == managed ]]; then orca_start; fi
    if [[ ${cfg[RUSTDESK]} == managed ]]; then rustdesk_start; fi
    inspect_units
    report
    client
    if [[ ${cfg[ORCA]} == managed ]]; then echo 'Next: verify HTTPS and pair a real phone; up alone does not prove access.'; fi
}

native_service() {
    local unit=relay-orca.service file=/etc/relay-orca/environment
    [[ $(systemctl show -p FragmentPath --value "$unit") == /etc/systemd/system/relay-orca.service && -f /etc/relay-orca/package.sha256 && -r $file ]] || fail 'native installation not found; run native/install as root first'
    grep -Fxq "ORCA_RELAY_PUBLIC_URL=${cfg[ORCA_ORIGIN]}" "$file" && grep -Fxq "PORT=${cfg[ORCA_PORT]}" "$file" &&
        grep -Fxq "ORCA_RELAY_AUTH_ISSUER=${cfg[ORCA_ISSUER]}" "$file" && grep -Fxq "ORCA_RELAY_JWKS_URL=${cfg[ORCA_JWKS]}" "$file" || fail 'profile does not match native service'
    if [[ $action == down ]]; then systemctl disable --now "$unit"; return; fi
    if [[ ${cfg[RUSTDESK]} == observe ]]; then rustdesk_listening || fail 'RustDesk sockets not confirmed'; fi
    if [[ $action == up ]]; then systemctl enable --now "$unit"; wait_for 'native readiness' orca_ready; fi
    systemctl is-active "$unit"
    if [[ $action == verify ]]; then orca_verify; fi
}

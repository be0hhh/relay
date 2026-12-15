rustdesk_register() {
    register hbbs "${cfg[RUSTDESK_IMAGE]}" "${cfg[RUSTDESK_HOST]}"
    register hbbr "${cfg[RUSTDESK_IMAGE]}"
}

rustdesk_listening() {
    local port found
    for port in t:21115 t:21116 u:21116 t:21117; do
        found=$(listeners "${port%:*}" "${port#*:}") || return 1
        [[ -n $found ]] || return 1
    done
}

rustdesk_preflight() {
    free_ports hbbs t:21115 t:21116 u:21116 t:21118
    free_ports hbbr t:21117 t:21119
    if [[ ( -d $state/rustdesk && -n $(ls -A -- "$state/rustdesk") ) || -n ${ids[hbbs]:-}${ids[hbbr]:-} ]]; then
        rustdesk_keys || fail 'RustDesk keys incomplete; recover from backup instead of rotating identity'
    fi
}

rustdesk_keys() { [[ -s $state/rustdesk/id_ed25519 && -s $state/rustdesk/id_ed25519.pub ]]; }

rustdesk_start() {
    local -a common=(--network host --mount "type=bind,src=$state/rustdesk,dst=/root" --workdir /root "${cfg[RUSTDESK_IMAGE]}")
    mkdir -p -- "$state/rustdesk"
    launch hbbs "${common[@]}" hbbs -r "${cfg[RUSTDESK_HOST]}:21117" -k _
    wait_for 'RustDesk identity' rustdesk_keys
    launch hbbr "${common[@]}" hbbr -k _
    wait_for 'RustDesk TCP/UDP listeners' rustdesk_listening
}

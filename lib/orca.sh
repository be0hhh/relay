orca_revision=f6c30d9cbfb7c5f8e6b964bac786f0d958c21611
orca_image=${cfg[ORCA_IMAGE]:-relay-orca:$orca_revision}

orca_caddy() {
    cat <<SITE
${cfg[ORCA_ORIGIN]} {
    @orca path /v1/assign /v1/resolve /v1/regions /v1/connect/* /v1/host/control /v1/host/data/*
    handle @orca {
        reverse_proxy 127.0.0.1:${cfg[ORCA_PORT]} {
            header_up X-Forwarded-For "{http.request.remote.host}, 127.0.0.1"
        }
    }
    handle {
        respond 404
    }
}
SITE
}

orca_register() {
    register orca "$orca_image" "${cfg[ORCA_ORIGIN]}" "${cfg[ORCA_PORT]}" "${cfg[ORCA_ISSUER]}" "${cfg[ORCA_JWKS]}" "${cfg[ORCA_TLS]}"
    if [[ ${cfg[ORCA_TLS]} == managed ]]; then register caddy "${cfg[CADDY_IMAGE]}" "$(orca_caddy)"; fi
}

orca_preflight() {
    local version
    require curl
    require jq
    version=$(docker version --format '{{.Server.Version}}')
    [[ $version =~ ^([0-9]+)\. && ${BASH_REMATCH[1]} -ge 28 ]] || fail 'Docker Engine 28+ required for localhost-only published ports'
    free_ports orca "t:${cfg[ORCA_PORT]}"
    if [[ ${cfg[ORCA_TLS]} == managed ]]; then free_ports caddy t:80 t:443; fi
    orca_jwks
    if [[ -e $state/orca || -e $state/assignment.env || -n ${ids[orca]:-} ]]; then
        [[ -s $state/assignment.env && -d $state/orca ]] || fail 'Orca key or data missing; restore state first'
        [[ $(stat -c %a "$state/assignment.env") == 600 && $(<"$state/assignment.env") =~ ^ORCA_RELAY_ASSIGNMENT_SIGNING_KEY=[a-f0-9]{64}$ ]] || fail 'invalid signing key file or permissions'
    fi
}

orca_build() {
    [[ -z ${cfg[ORCA_IMAGE]} ]] || return 0
    if docker image inspect "$orca_image" >/dev/null 2>&1; then return 0; fi
    require git
    builddir=$(mktemp -d)
    git -C "$builddir" init -q
    git -C "$builddir" fetch --depth=1 --no-tags https://github.com/stablyai/orca.git "$orca_revision"
    git -C "$builddir" archive "$orca_revision:cloud" | docker build -f apps/relay/Dockerfile -t "$orca_image" -
}

orca_ready() {
    local body
    body=$(curl -q --noproxy '*' -fs --max-time 3 "http://127.0.0.1:${cfg[ORCA_PORT]}/ready") || return 1
    [[ $body == '{"ok":true}' ]]
}

orca_start() {
    local uid=$EUID gid origin=${cfg[ORCA_ORIGIN]} key
    gid=$(id -g)
    if ((uid==0)); then uid=1000; gid=1000; fi
    if [[ -z ${ids[orca]:-} ]]; then
        orca_build
        if [[ ! -e $state/assignment.env ]]; then
            key=$(openssl rand -hex 32)
            printf 'ORCA_RELAY_ASSIGNMENT_SIGNING_KEY=%s\n' "$key" > "$state/assignment.env.new"
            mv -- "$state/assignment.env.new" "$state/assignment.env"
        fi
        mkdir -p -- "$state/orca"
        if ((EUID==0)); then chown "$uid:$gid" "$state/orca"; fi
    fi
    launch orca --publish "127.0.0.1:${cfg[ORCA_PORT]}:8080/tcp" --user "$uid:$gid" --cap-drop ALL \
        --mount "type=bind,src=$state/orca,dst=/data" --env-file "$state/assignment.env" \
        -e PORT=8080 -e ORCA_RELAY_DATA_DIR=/data -e ORCA_RELAY_ROLE=combined \
        -e "ORCA_RELAY_PUBLIC_URL=$origin" -e "ORCA_RELAY_CELL_URL=$origin" \
        -e "ORCA_RELAY_AUTH_ISSUER=${cfg[ORCA_ISSUER]}" -e "ORCA_RELAY_JWKS_URL=${cfg[ORCA_JWKS]}" \
        -e "ORCA_RELAY_ADMIN_AUDIENCE=$origin" -e ORCA_RELAY_DEPLOY_SERVICE_ACCOUNT=disabled@relay.invalid \
        "$orca_image"
    wait_for 'Orca database and verification keys' orca_ready
    if [[ ${cfg[ORCA_TLS]} == managed ]]; then
        if [[ -z ${ids[caddy]:-} ]]; then
            mkdir -p -- "$state/caddy"
            { printf '{\n    admin off\n    servers {\n        protocols h1 h2\n    }\n}\n'; orca_caddy; } > "$state/Caddyfile"
        fi
        launch caddy --network host --mount "type=bind,src=$state/caddy,dst=/data" \
            --mount "type=bind,src=$state/Caddyfile,dst=/etc/caddy/Caddyfile,readonly" "${cfg[CADDY_IMAGE]}"
    fi
}

orca_verify() {
    local code path expected
    require curl
    require jq
    orca_jwks
    orca_ready || fail 'Orca /ready failed or degraded'
    for path in assign admin/runtime-status; do
        expected=401
        if [[ $path == admin/* ]]; then expected=404; fi
        code=$(curl -q -sS --noproxy '*' --max-time 8 -X POST -o /dev/null -w '%{http_code}' "${cfg[ORCA_ORIGIN]}/v1/$path")
        [[ $code == "$expected" ]] || fail "Orca HTTPS /v1/$path returned $code, expected $expected"
    done
    printf '%s\n' 'Orca: TLS, readiness, unauthenticated assignment rejection and hidden admin route OK; phone pairing NOT tested.'
}

orca_jwks() {
    curl -q --noproxy '*' -fsS --max-time 10 --max-filesize 1048576 "${cfg[ORCA_JWKS]}" |
        jq -e 'any(.keys[]; .kty == "EC" and .crv == "P-256" and (.alg // "ES256") == "ES256" and (.use // "sig") == "sig" and .x and .y)' >/dev/null ||
        fail 'JWKS must publish a compatible EC P-256 verification key; never disable authentication'
}

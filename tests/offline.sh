#!/usr/bin/env bash
set -Eeuo pipefail
cd -- "$(dirname -- "$0")/.."
export sandbox
sandbox=$(mktemp -d)
trap 'rm -rf -- "$sandbox"' EXIT
trap 'echo "failure at line $LINENO" >&2' ERR
mkdir "$sandbox/bin"
for cmd in docker curl ss ssh; do ln -s "$PWD/tests/fake" "$sandbox/bin/$cmd"; done
export PATH="$sandbox/bin:$PATH" XDG_STATE_HOME="$sandbox/state" XDG_CONFIG_HOME="$sandbox/config"
export KEYS='{"keys":[{"kty":"EC","crv":"P-256","x":"stub","y":"stub"}]}'
conf=$sandbox/test.conf
run() { ./relay --config "$conf" "$@"; }
reject() { if run "$@" >"$sandbox/out" 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }

cp example.conf "$conf"
run --ssh box plan > "$sandbox/out"
[[ ! -e $sandbox/calls && ! -e $XDG_STATE_HOME ]]
reject --ssh '-oProxyCommand=bad' up
reject down
printf 'RUSTDESK=$(touch %s/unwanted)\n' "$sandbox" > "$conf"
reject up
[[ ! -e $sandbox/unwanted ]]
printf 'RUSTDESK=observe\nRUSTDESK=off\n' > "$conf"; reject up
printf 'ORCA=managed\nORCA_ORIGIN=http://unsafe.test\n' > "$conf"; reject up
printf 'RUSTDESK=managed\nRUSTDESK_HOST=rustdesk.example.org\n' > "$conf"; reject up
[[ ! -s $sandbox/calls ]]
cp example.conf "$conf"
EXISTING=1 run up > "$sandbox/out"
if grep -Eq '^docker |^ssh |^curl ' "$sandbox/calls"; then exit 1; fi

cat > "$conf" <<'PROFILE'
RUSTDESK=managed
RUSTDESK_HOST=rd.project.test
ORCA=managed
ORCA_ORIGIN=https://relay.project.test
ORCA_ISSUER=https://auth.project.test
ORCA_JWKS=https://auth.project.test/jwks
ORCA_IMAGE=stub/orca:1.0
ORCA_TLS=managed
PROFILE
run caddy | grep 'reverse_proxy 127.0.0.1:16768' >/dev/null
[[ $(run desktop -- bash -c 'echo "$ORCA_RELAY_URL"') == https://relay.project.test ]]
BUSY_PORT=443 reject up
BUSY_PORT=21116 reject up
KEYS='{"keys":[]}' reject up
if grep -q '^docker create' "$sandbox/calls"; then exit 1; fi
FAIL_START=relay-caddy reject up
[[ ! -e $sandbox/relay-caddy && ! -e $sandbox/relay-orca ]]
run --ssh box up > "$sandbox/out"
grep -q 'StrictHostKeyChecking=yes' "$sandbox/calls"
grep -q 'PUBLIC-TEST' "$sandbox/out"
if grep -q 'PRIVATE-TEST' "$sandbox/out"; then exit 1; fi
grep -q '127.0.0.1:16768:8080/tcp' "$sandbox/calls"
grep -q 'ORCA_RELAY_ROLE=combined' "$sandbox/calls"
[[ $(stat -c %a "$XDG_STATE_HOME/relay/assignment.env") == 600 ]]
secret=$(<"$XDG_STATE_HOME/relay/assignment.env")
if grep -Fq "$secret" "$sandbox/out" "$sandbox/calls"; then exit 1; fi
run verify >/dev/null
: > "$sandbox/calls"
run up >/dev/null
if grep -Eq '^docker (start|create|stop|rm) ' "$sandbox/calls"; then exit 1; fi
sed -i 's/relay.project.test/changed.project.test/' "$conf"
reject up
sed -i 's/changed.project.test/relay.project.test/' "$conf"
# A foreign label blocks the entire down, even for the other three services.
cp "$sandbox/relay-orca" "$sandbox/before"
sed -i 's/ [a-f0-9]\{32\} / foreign /' "$sandbox/relay-orca"
reject down --yes
[[ -e $sandbox/relay-hbbr && -e $sandbox/relay-caddy ]]
mv "$sandbox/before" "$sandbox/relay-orca"
run down --yes >/dev/null
[[ ! -e $sandbox/relay-orca && -s $XDG_STATE_HOME/relay/rustdesk/id_ed25519 ]]
[[ $(<"$XDG_STATE_HOME/relay/assignment.env") == "$secret" ]]
# Do not silently mint a new identity on a damaged deployment.
rm "$XDG_STATE_HOME/relay/rustdesk/id_ed25519"
reject up
grep -q 'RustDesk keys incomplete' "$sandbox/out"
sed -i '/RUSTDESK=managed/cRUSTDESK=observe' "$conf"
sed -i '/ORCA_TLS=managed/cORCA_TLS=external' "$conf"
reject up
grep -q 'existing RustDesk not confirmed' "$sandbox/out"
: > "$sandbox/calls"
EXISTING=1 BUSY_PORT=443 run up >/dev/null
EXISTING=1 run verify >/dev/null
run down --yes >/dev/null
if grep -Eq '^docker .*relay-(hbbs|hbbr|caddy)' "$sandbox/calls"; then exit 1; fi
printf 'RUSTDESK=managed\nRUSTDESK_HOST=192.0.2.1\n' > "$conf"
run plan >/dev/null
printf 'RUSTDESK=managed\nRUSTDESK_HOST=192.0.2.256\n' > "$conf"
reject plan
cat > "$conf" <<'PROFILE'
RUSTDESK=observe
ORCA=managed
ORCA_RUNTIME=systemd
ORCA_ORIGIN=https://relay.project.test
ORCA_ISSUER=https://auth.project.test
ORCA_JWKS=https://auth.project.test/jwks
PROFILE
: > "$sandbox/calls"
run --ssh box plan > "$sandbox/out"
grep -q 'Orca systemd:' "$sandbox/out"
run caddy > "$sandbox/out"
grep -q '/v1/host/control' "$sandbox/out"
if grep -q '/v1/admin/' "$sandbox/out"; then exit 1; fi
sed -i 's/RUSTDESK=observe/RUSTDESK=managed\nRUSTDESK_HOST=rd.project.test/' "$conf"
reject up
sed -i 's/RUSTDESK=managed/RUSTDESK=observe/' "$conf"
echo 'ORCA_TLS=managed' >> "$conf"
reject up
[[ ! -s $sandbox/calls ]]
echo 'Offline CLI, transport, configuration, preflight, rollback and identity tests passed.'

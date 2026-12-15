#!/bin/bash

# SPDX-FileCopyrightText: 2026 Zextras <https://www.zextras.com>
#
# SPDX-License-Identifier: AGPL-3.0-only

set -e

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
CONFIGS="$REPO_ROOT/videoserver/videoserver/carbonio-videoserver-configs"
PKGBUILD="$REPO_ROOT/videoserver/videoserver/PKGBUILD"
SHIPPED_CFG="$REPO_ROOT/videoserver/videoserver/livekit.yaml"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
mkdir "$TEST_DIR/bin" "$TEST_DIR/etc" "$TEST_DIR/kv"

export LIVEKIT_CONF_DIR="$TEST_DIR/etc"
export JANUS_CFG="$TEST_DIR/janus.jcfg"
export TOKEN_DROPIN="$TEST_DIR/systemd/carbonio-videoserver.service.d/override.conf"
export SYSTEMD_RUNTIME_DIR="$TEST_DIR/run-systemd"
LIVEKIT_CFG="$LIVEKIT_CONF_DIR/livekit.yaml"
LIVEKIT_KEYS="$LIVEKIT_CONF_DIR/livekit-keys.yaml"
LIVEKIT_ENV="$LIVEKIT_CONF_DIR/livekit.env"
UNIT="$REPO_ROOT/videoserver/videoserver/carbonio-videoserver.service"
HCL_TEMPLATE_FILE="$REPO_ROOT/videoserver/videoserver/carbonio-videoserver-template.hcl"
WRAPPER="$REPO_ROOT/videoserver/videoserver/start-livekit-server"
KV_API_KEY="carbonio-videoserver/livekit/api-key"
KV_API_SECRET="carbonio-videoserver/livekit/api-secret"
cp "$SHIPPED_CFG" "$LIVEKIT_CFG"

cat >"$TEST_DIR/bin/consul" <<'EOF'
#!/bin/bash
[ -n "$STUB_CONSUL_DOWN" ] && exit 1
ARGS="$*"
CMD="$1 $2"
shift 2
CAS=""
while [[ "$1" == -?* ]]; do
  case "$1" in
    -cas) CAS=1 ;;
    -modify-index=*) [[ "${1#*=}" == 0 ]] || CAS="" ;;
  esac
  shift
done
KEY=$1
FILE="$STUB_KV/$(printf '%s' "$KEY" | tr / %)"
case "$CMD" in
  "kv get")
    [ -f "$FILE" ] || exit 1
    cat "$FILE"
    echo
    ;;
  "kv put")
    printf '%s\n' "$ARGS" >>"$STUB_CONSUL_PUTS"
    if [ "$2" = "-" ]; then VALUE=$(cat); else VALUE=$2; fi
    if [ -n "$CAS" ]; then
      if [ "$KEY" = "$STUB_RACE_KEY" ] && [ ! -f "$FILE" ]; then
        printf '%s' "$STUB_RACE_VALUE" >"$FILE"
      fi
      [ -f "$FILE" ] && exit 1
    fi
    printf '%s' "$VALUE" >"$FILE"
    ;;
  *) exit 1 ;;
esac
EOF
cat >"$TEST_DIR/bin/chown" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_CHOWNS"
[ "$1" != "$STUB_CHOWN_FAIL_OWNER" ]
EOF
cat >"$TEST_DIR/bin/curl" <<'EOF'
#!/bin/sh
[ -n "$STUB_PUBLIC_IP" ] && printf '%s' "$STUB_PUBLIC_IP"
EOF
printf '#!/bin/sh\necho "10.0.0.5 172.17.0.1 "\n' >"$TEST_DIR/bin/hostname"
cat >"$TEST_DIR/bin/dpkg-query" <<'EOF'
#!/bin/sh
[ "$1" = -s ] && [ "$2" = "$STUB_CONFS_PKG" ] && [ -n "$STUB_CONFFILE_MD5" ] || exit 1
printf 'Package: %s\nStatus: install ok installed\nConffiles:\n %s %s\n' "$2" "$STUB_CONFFILE" "$STUB_CONFFILE_MD5"
EOF
cat >"$TEST_DIR/bin/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_SYSTEMCTL"
EOF
chmod +x "$TEST_DIR/bin/"*

export PATH="$TEST_DIR/bin:$PATH"
export STUB_KV="$TEST_DIR/kv"
export STUB_CONSUL_PUTS="$TEST_DIR/consul-puts"
export STUB_CHOWNS="$TEST_DIR/chowns"
export STUB_SYSTEMCTL="$TEST_DIR/systemctl-calls"
export STUB_PUBLIC_IP='203.0.113.7'
touch "$STUB_CONSUL_PUTS" "$STUB_SYSTEMCTL"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

assert_contains() {
  grep -Fq -- "$2" "$1" || fail "$(basename "$1") does not contain: $2"
}

assert_line() {
  grep -Fxq -- "$2" "$1" || fail "$(basename "$1") has no line: $2"
}

assert_in_section() {
  awk -v section="$2:" -v line="$3" '
    /^[^[:space:]#]/ { inside = ($0 == section) }
    inside && $0 == line { found = 1 }
    END { exit !found }
  ' "$1" || fail "$(basename "$1") has no line '$3' under $2"
}

file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

file_inode() {
  stat -c '%i' "$1" 2>/dev/null || stat -f '%i' "$1"
}

kv() {
  cat "$STUB_KV/$(printf '%s' "$1" | tr / %)"
}

edit() {
  sed -e "$2" "$1" >"$1.edit" && mv "$1.edit" "$1"
}

yaml_with_node_ip() {
  awk -v line="$1" '{ print } $0 == "rtc:" { print line }' "$SHIPPED_CFG" >"$LIVEKIT_CFG"
}

assert_yaml_is_shipped() {
  cmp -s "$LIVEKIT_CFG" "$SHIPPED_CFG" || fail "livekit.yaml differs from the shipped file"
}

# The shipped configuration keeps the API on loopback, media on the Janus port range and no STUN, TURN or ICE/TCP.
assert_line "$SHIPPED_CFG" 'port: 7880'
assert_in_section "$SHIPPED_CFG" bind_addresses '  - "127.0.0.1"'
assert_line "$SHIPPED_CFG" 'key_file: /etc/carbonio/videoserver/livekit-keys.yaml'
if grep -Eq '^[[:space:]]+node_ip:' "$SHIPPED_CFG"; then
  fail "livekit.yaml sets node_ip, which would override NODE_IP from livekit.env"
fi
assert_in_section "$SHIPPED_CFG" rtc '  use_external_ip: false'
assert_in_section "$SHIPPED_CFG" rtc '  port_range_start: 20000'
assert_in_section "$SHIPPED_CFG" rtc '  port_range_end: 40000'
assert_in_section "$SHIPPED_CFG" rtc '  tcp_port: 0'
assert_in_section "$SHIPPED_CFG" room '  auto_create: false'
assert_in_section "$SHIPPED_CFG" turn '  enabled: false'
assert_in_section "$SHIPPED_CFG" audio '  active_level: 65'
assert_in_section "$SHIPPED_CFG" audio '  min_percentile: 25'
assert_in_section "$SHIPPED_CFG" audio '  update_interval: 160'
assert_in_section "$SHIPPED_CFG" audio '  smooth_intervals: 2'
CODECS=$(awk '/^[^[:space:]#]/ { room = ($0 == "room:") } room && /^[[:space:]]+- mime:/ { print $3 }' "$SHIPPED_CFG" | paste -sd ' ' -)
[[ "$CODECS" == "audio/opus video/VP8 video/H264" ]] || fail "room.enabled_codecs is '$CODECS', not Opus, VP8 and H264"
if grep -Eq '^(prometheus|prometheus_port|development|debug_handler|redis):|stun_servers|turn_servers|udp_port' "$SHIPPED_CFG"; then
  fail "livekit.yaml enables Prometheus, development mode, Redis, STUN/TURN servers or a UDP mux"
fi

# Webhooks go to the sidecar upstream towards carbonio-ws-collaboration; the start wrapper names the signing key.
WEBHOOK_URLS=$(awk '/^[^[:space:]#]/ { wh = ($0 == "webhook:") } wh && /^[[:space:]]+- / { print $2 }' "$SHIPPED_CFG" | paste -sd ' ' -)
[[ "$WEBHOOK_URLS" == "http://127.0.0.1:20001/videoserver/webhooks" ]] || fail "webhook.urls is '$WEBHOOK_URLS'"
! grep -Eq '^[[:space:]]*api_key:' "$SHIPPED_CFG" || fail "livekit.yaml names an API key"
UPSTREAM=$(awk '/destination_name/ { ws = ($0 ~ /"carbonio-ws-collaboration"/) }
  ws && /local_bind_address/ { gsub(/"/, "", $3); addr = $3 }
  ws && /local_bind_port/ { print addr ":" $3; exit }' "$HCL_TEMPLATE_FILE")
[[ "$UPSTREAM" == 127.0.0.1:20001 ]] || fail "carbonio-ws-collaboration upstream is '$UPSTREAM', the webhook URL needs 127.0.0.1:20001"
assert_line "$UNIT" 'ExecStart=/usr/libexec/carbonio-videoserver/start-livekit-server --config /etc/carbonio/videoserver/livekit.yaml'
[[ "$(grep -c '^EnvironmentFile=' "$UNIT")" -eq 1 ]] || fail "the unit needs a file other than livekit.env to start"
grep -Eq '"\$\{pkgdir\}/usr/libexec/carbonio-videoserver/start-livekit-server"' "$PKGBUILD" || fail "PKGBUILD does not install the start wrapper"
[[ -x "$WRAPPER" ]] || fail "start-livekit-server is not executable"

# First run: a key pair is created in Consul without a race and written to the key file; livekit.env gets the public IP.
YAML_INODE=$(file_inode "$LIVEKIT_CFG")
OUT=$("$CONFIGS" 2>&1)
API_KEY=$(kv "$KV_API_KEY")
API_SECRET=$(kv "$KV_API_SECRET")
[[ "$API_KEY" =~ ^API[0-9a-f]{12}$ ]] || fail "unexpected api key: $API_KEY"
[[ "$API_SECRET" =~ ^[0-9a-f]{64}$ ]] || fail "api secret is not 64 hex characters"
assert_line "$LIVEKIT_KEYS" "$API_KEY: \"$API_SECRET\""
[[ "$(wc -l <"$LIVEKIT_KEYS")" -eq 1 ]] || fail "key file has more than one line"
[[ "$(file_mode "$LIVEKIT_KEYS")" == 640 ]] || fail "fresh key file has mode $(file_mode "$LIVEKIT_KEYS")"
grep -q "^root:videoserver .*/livekit-keys.yaml.tmp" "$STUB_CHOWNS" || fail "key file not given to root:videoserver"
[[ "$(grep -c -- "-cas -modify-index=0 carbonio-videoserver/livekit/api-[a-z]* -$" "$STUB_CONSUL_PUTS")" -eq 2 ]] ||
  fail "key pair not created with check-and-set from stdin"
[[ "$(grep -c carbonio-videoserver/livekit/ "$STUB_CONSUL_PUTS")" -eq 2 ]] || fail "unexpected Consul writes"
if grep -Fq -- "$API_SECRET" "$STUB_CONSUL_PUTS" || grep -Fq -- "$API_SECRET" <<<"$OUT"; then
  fail "api secret leaked on a command line or in the output"
fi
assert_line "$LIVEKIT_ENV" 'NODE_IP=203.0.113.7'
[[ "$(grep -vc '^#' "$LIVEKIT_ENV")" -eq 1 ]] || fail "livekit.env has more than the NODE_IP line"
assert_contains <(printf '%s' "$OUT") "LiveKit node IP: 203.0.113.7 (public address detected with ifconfig.me), written to $LIVEKIT_ENV"
[[ "$(file_mode "$LIVEKIT_ENV")" == 644 ]] || fail "livekit.env has mode $(file_mode "$LIVEKIT_ENV")"
grep -q "^root:root .*/livekit.env.tmp" "$STUB_CHOWNS" || fail "livekit.env not given to root:root"
! grep -Fq -- "$API_KEY" <<<"$OUT" || fail "api key name printed"
assert_yaml_is_shipped
[[ "$(file_inode "$LIVEKIT_CFG")" == "$YAML_INODE" ]] || fail "livekit.yaml was replaced"

# The start wrapper names the key of the key file in the environment, prints nothing and passes its arguments.
cat >"$TEST_DIR/bin/livekit-server" <<'EOF'
#!/bin/sh
printf '%s\n' "key=${LIVEKIT_WEBHOOK_API_KEY-unset}" "args=$*" >"$STUB_LIVEKIT_RUN"
EOF
chmod +x "$TEST_DIR/bin/livekit-server"
sed -e "s#/etc/carbonio/videoserver/livekit-keys.yaml#$LIVEKIT_KEYS#" \
  -e "s#/opt/zextras/common/bin/livekit-server#$TEST_DIR/bin/livekit-server#" "$WRAPPER" >"$TEST_DIR/start-livekit-server"
[[ "$(grep -cF "$TEST_DIR/" "$TEST_DIR/start-livekit-server")" -eq 2 ]] || fail "start wrapper paths not found"
export STUB_LIVEKIT_RUN="$TEST_DIR/livekit-run"
run_wrapper() {
  rm -f "$STUB_LIVEKIT_RUN"
  WRAPPER_OUT=$(env -u LIVEKIT_WEBHOOK_API_KEY sh "$TEST_DIR/start-livekit-server" --config /etc/carbonio/videoserver/livekit.yaml 2>&1)
  [[ -z "$WRAPPER_OUT" ]] || fail "start wrapper printed something"
  assert_line "$STUB_LIVEKIT_RUN" "args=--config /etc/carbonio/videoserver/livekit.yaml"
  [[ "$(wc -l <"$STUB_LIVEKIT_RUN")" -eq 2 ]] || fail "start wrapper named more than one key"
}
run_wrapper
assert_line "$STUB_LIVEKIT_RUN" "key=$API_KEY"
cp -p "$LIVEKIT_KEYS" "$TEST_DIR/keys.bak"
printf '%s\n' '# edited by hand' 'APIhand-edited_1: plainsecret' 'APIsecond: "other"' >"$LIVEKIT_KEYS"
run_wrapper
assert_line "$STUB_LIVEKIT_RUN" "key=APIhand-edited_1"
rm "$LIVEKIT_KEYS"
run_wrapper
assert_line "$STUB_LIVEKIT_RUN" "key=unset"
mv "$TEST_DIR/keys.bak" "$LIVEKIT_KEYS"

# Second run: the stored pair is reused, Consul is not written again and the key file keeps its content.
KEYS_BEFORE=$(cat "$LIVEKIT_KEYS")
PUTS=$(wc -l <"$STUB_CONSUL_PUTS")
"$CONFIGS" >/dev/null
[[ "$(wc -l <"$STUB_CONSUL_PUTS")" -eq "$PUTS" ]] || fail "second run wrote to Consul"
[[ "$(cat "$LIVEKIT_KEYS")" == "$KEYS_BEFORE" ]] || fail "second run changed the key file"
[[ "$(kv "$KV_API_SECRET")" == "$API_SECRET" ]] || fail "second run changed the stored secret"

# The drop-in older setups wrote with the Consul token is removed only when it is exactly theirs; the token is never printed.
[[ ! -s "$STUB_SYSTEMCTL" ]] || fail "systemctl called without a drop-in"
TOKEN="test-$RANDOM-$RANDOM-$RANDOM"
printf '%s\n' "$TOKEN" >"$TEST_DIR/token"
DROPIN_DIR=$(dirname "$TOKEN_DROPIN")
old_dropin() {
  mkdir -p "$DROPIN_DIR"
  cat >"$TOKEN_DROPIN" <<DROPIN
[Service]
Environment="CONSUL_HTTP_TOKEN=$(cat "$TEST_DIR/token")"
DROPIN
  chmod 0600 "$TOKEN_DROPIN"
}
configs_with_dropin() {
  : >"$STUB_SYSTEMCTL"
  OUT=$("$CONFIGS" 2>&1) || fail "configs failed with a drop-in in place"
  ! grep -Fq -- "$TOKEN" <<<"$OUT" || fail "the Consul token was printed"
}
mkdir "$SYSTEMD_RUNTIME_DIR"
old_dropin
configs_with_dropin
[[ ! -e "$TOKEN_DROPIN" ]] || fail "drop-in written by an older setup not removed"
[[ ! -e "$DROPIN_DIR" ]] || fail "empty drop-in directory left"
[[ "$(cat "$STUB_SYSTEMCTL")" == daemon-reload ]] || fail "systemd not reloaded after removing the drop-in"
assert_contains <(printf '%s' "$OUT") "Removed $TOKEN_DROPIN"
rmdir "$SYSTEMD_RUNTIME_DIR"
old_dropin
configs_with_dropin
[[ ! -e "$TOKEN_DROPIN" ]] || fail "drop-in not removed when systemd is not running"
[[ ! -s "$STUB_SYSTEMCTL" ]] || fail "daemon-reload called although systemd is not running"
mkdir "$SYSTEMD_RUNTIME_DIR"
N=0
for VARIANT in \
  $'# local change\n[Service]\nEnvironment="CONSUL_HTTP_TOKEN=@T@"\n' \
  $'[Service]\nEnvironment="CONSUL_HTTP_TOKEN=@T@"\nLimitNOFILE=65536\n' \
  $'[Service]\nEnvironment="CONSUL_HTTP_TOKEN=@T@" "HTTP_PROXY=http://proxy:3128"\n' \
  $'[Service]\n\nEnvironment="CONSUL_HTTP_TOKEN=@T@"\n' \
  $'[Service]\nEnvironment="CONSUL_HTTP_TOKEN=@T@"\n\n' \
  $'[Service]\nLimitNOFILE=65536\n'; do
  N=$((N + 1))
  mkdir -p "$DROPIN_DIR"
  printf '%s' "${VARIANT//@T@/$TOKEN}" >"$TOKEN_DROPIN"
  cp "$TOKEN_DROPIN" "$TEST_DIR/dropin.before"
  configs_with_dropin
  cmp -s "$TOKEN_DROPIN" "$TEST_DIR/dropin.before" || fail "edited drop-in $N was changed or removed"
  [[ ! -s "$STUB_SYSTEMCTL" ]] || fail "daemon-reload called for kept drop-in $N"
  if [[ "$VARIANT" == *CONSUL_HTTP_TOKEN* ]]; then
    assert_contains <(printf '%s' "$OUT") "$TOKEN_DROPIN was edited after an older setup wrote it and is kept"
  elif grep -Fq -- "$TOKEN_DROPIN" <<<"$OUT"; then
    fail "drop-in $N without the token was reported"
  fi
done
rm -f "$TOKEN_DROPIN"
old_dropin
mv "$TOKEN_DROPIN" "$TEST_DIR/managed.conf"
ln -s "$TEST_DIR/managed.conf" "$TOKEN_DROPIN"
configs_with_dropin
[[ -L "$TOKEN_DROPIN" && -f "$TEST_DIR/managed.conf" ]] || fail "a symlinked drop-in was removed"
[[ ! -s "$STUB_SYSTEMCTL" ]] || fail "daemon-reload called for a symlinked drop-in"
rm -f "$TOKEN_DROPIN" "$TEST_DIR/managed.conf" "$TEST_DIR/token"
rmdir "$DROPIN_DIR" "$SYSTEMD_RUNTIME_DIR"

# Another node wins the race for each key: both nodes end up with the stored values.
for RACE in "$KV_API_KEY" "$KV_API_SECRET"; do
  rm -f "$STUB_KV"/* "$LIVEKIT_KEYS"
  case "$RACE" in
    "$KV_API_KEY") WINNER='APIwinner0000' ;;
    *) WINNER='winner0000000000000000000000000000000000000000000000000000000000' ;;
  esac
  STUB_RACE_KEY=$RACE STUB_RACE_VALUE=$WINNER "$CONFIGS" >/dev/null
  [[ "$(kv "$RACE")" == "$WINNER" ]] || fail "the race winner was overwritten in $RACE"
  assert_contains "$LIVEKIT_KEYS" "$WINNER"
  assert_line "$LIVEKIT_KEYS" "$(kv "$KV_API_KEY"): \"$(kv "$KV_API_SECRET")\""
  run_wrapper
  assert_line "$STUB_LIVEKIT_RUN" "key=$(kv "$KV_API_KEY")"
done
API_KEY=$(kv "$KV_API_KEY")
API_SECRET=$(kv "$KV_API_SECRET")

# livekit.env is never overwritten: an admin value survives every later run, whatever the detection finds.
printf '%s\n' '# office NAT' 'NODE_IP=198.51.100.1' >"$LIVEKIT_ENV"
cp "$LIVEKIT_ENV" "$TEST_DIR/admin.env"
INODE=$(file_inode "$LIVEKIT_ENV")
OUT=$(STUB_PUBLIC_IP='192.0.2.99' "$CONFIGS" 2>&1)
cmp -s "$LIVEKIT_ENV" "$TEST_DIR/admin.env" || fail "admin livekit.env changed"
[[ "$(file_inode "$LIVEKIT_ENV")" == "$INODE" ]] || fail "admin livekit.env rewritten"
assert_contains <(printf '%s' "$OUT") "LiveKit node IP: 198.51.100.1 (from $LIVEKIT_ENV, left unchanged)"
printf 'NODE_IP="198.51.100.2"\n' >"$LIVEKIT_ENV"
OUT=$("$CONFIGS" 2>&1)
assert_contains <(printf '%s' "$OUT") "LiveKit node IP: 198.51.100.2 (from $LIVEKIT_ENV, left unchanged)"
for BAD in 'NODE_IP=' 'NODE_IP=198.51.100.300' '# NODE_IP=198.51.100.1'; do
  printf '%s\n' "$BAD" >"$LIVEKIT_ENV"
  cp "$LIVEKIT_ENV" "$TEST_DIR/bad.env"
  OUT=$("$CONFIGS" 2>&1)
  cmp -s "$LIVEKIT_ENV" "$TEST_DIR/bad.env" || fail "livekit.env with '$BAD' was overwritten"
  assert_contains <(printf '%s' "$OUT") 'is not an IPv4 address'
done
assert_yaml_is_shipped

# Without livekit.env, a livekit.yaml that still sets rtc.node_ip (an edited conffile kept at an upgrade) is the first
# source, and livekit.yaml itself is left as it is.
rm "$LIVEKIT_ENV"
yaml_with_node_ip '  node_ip: "198.51.100.4" # set by an earlier setup'
cp "$LIVEKIT_CFG" "$TEST_DIR/old.yaml"
OUT=$(STUB_PUBLIC_IP='192.0.2.99' "$CONFIGS" 2>&1)
assert_line "$LIVEKIT_ENV" 'NODE_IP=198.51.100.4'
assert_contains <(printf '%s' "$OUT") "LiveKit node IP: 198.51.100.4 (rtc.node_ip of $LIVEKIT_CFG)"
cmp -s "$LIVEKIT_CFG" "$TEST_DIR/old.yaml" || fail "configs modified livekit.yaml"
for EMPTY in '  node_ip: ""' "  node_ip: ''" '  node_ip:' '  # node_ip: "198.51.100.4"'; do
  rm "$LIVEKIT_ENV"
  yaml_with_node_ip "$EMPTY"
  "$CONFIGS" >/dev/null
  assert_line "$LIVEKIT_ENV" 'NODE_IP=203.0.113.7'
done

# A node_ip left in livekit.yaml that differs from livekit.env is reported: LiveKit gives it precedence.
yaml_with_node_ip '  node_ip: "198.51.100.5"'
OUT=$("$CONFIGS" 2>&1)
assert_contains <(printf '%s' "$OUT") "rtc.node_ip 198.51.100.5 in $LIVEKIT_CFG overrides $LIVEKIT_ENV"
assert_line "$LIVEKIT_ENV" 'NODE_IP=203.0.113.7'
cp "$SHIPPED_CFG" "$LIVEKIT_CFG"

# Upgrade from Janus: the nat_1_1_mapping the admin set becomes the node IP; placeholders do not.
printf 'nat: {\n\tnat_1_1_mapping = "198.51.100.9,10.0.0.1"\n\tkeep_private_host = true\n}\n' >"$JANUS_CFG"
rm "$LIVEKIT_ENV"
"$CONFIGS" >/dev/null
assert_line "$LIVEKIT_ENV" 'NODE_IP=198.51.100.9'
for JANUS_LINE in "\tnat_1_1_mapping = \"\${PUBLIC_IP_ADDRESS}\"" '\tnat_1_1_mapping = ""' '\t#nat_1_1_mapping = "198.51.100.9"'; do
  # shellcheck disable=SC2059
  printf "nat: {\n${JANUS_LINE}\n}\n" >"$JANUS_CFG"
  rm "$LIVEKIT_ENV"
  "$CONFIGS" >/dev/null
  assert_line "$LIVEKIT_ENV" 'NODE_IP=203.0.113.7'
done
rm "$JANUS_CFG"

# Without a usable public IP the first local address is used, so LiveKit never asks a public STUN server.
for PUBLIC in '' '<html>error</html>' '203.0.113.300'; do
  rm "$LIVEKIT_ENV"
  OUT=$(STUB_PUBLIC_IP=$PUBLIC "$CONFIGS" 2>&1)
  assert_line "$LIVEKIT_ENV" 'NODE_IP=10.0.0.5'
  assert_contains <(printf '%s' "$OUT") '(public address not detected, first local address)'
done
assert_yaml_is_shipped

# Rendering is atomic: the file is replaced, never edited in place, and a failed render keeps the old one.
INODE=$(file_inode "$LIVEKIT_KEYS")
"$CONFIGS" >/dev/null
[[ "$(file_inode "$LIVEKIT_KEYS")" != "$INODE" ]] || fail "key file edited in place"
KEYS_BEFORE=$(cat "$LIVEKIT_KEYS")
if STUB_CHOWN_FAIL_OWNER=root:videoserver "$CONFIGS" >/dev/null 2>&1; then
  fail "configs succeeded although the key file could not be installed"
fi
[[ "$(cat "$LIVEKIT_KEYS")" == "$KEYS_BEFORE" ]] || fail "failed render touched the key file"
rm "$LIVEKIT_ENV"
if STUB_CHOWN_FAIL_OWNER=root:root "$CONFIGS" >/dev/null 2>&1; then
  fail "configs succeeded although livekit.env could not be installed"
fi
[[ ! -e "$LIVEKIT_ENV" ]] || fail "failed render left a livekit.env"
if compgen -G "$LIVEKIT_CONF_DIR/*.tmp.*" >/dev/null; then
  fail "temporary files left in $LIVEKIT_CONF_DIR"
fi

# Consul unreachable: the key file in place is kept and livekit.env is still written.
OUT=$(STUB_CONSUL_DOWN=1 "$CONFIGS" 2>&1)
[[ "$(cat "$LIVEKIT_KEYS")" == "$KEYS_BEFORE" ]] || fail "key file changed while Consul was down"
assert_contains <(printf '%s' "$OUT") "keeping the existing $LIVEKIT_KEYS"
assert_line "$LIVEKIT_ENV" 'NODE_IP=203.0.113.7'

# Consul unreachable and no usable key file: fail and write nothing.
: >"$LIVEKIT_KEYS"
if STUB_CONSUL_DOWN=1 "$CONFIGS" >/dev/null 2>&1; then
  fail "configs succeeded with no Consul and an empty key file"
fi
rm "$LIVEKIT_KEYS"
if OUT=$(STUB_CONSUL_DOWN=1 "$CONFIGS" 2>&1); then
  fail "configs succeeded with no Consul and no key file"
fi
assert_contains <(printf '%s' "$OUT") 'or Consul is not reachable'
[[ ! -e "$LIVEKIT_KEYS" ]] || fail "key file written without Consul"

# A key pair Consul returns with characters the key file cannot carry is refused, the old file stays.
"$CONFIGS" >/dev/null
KEYS_BEFORE=$(cat "$LIVEKIT_KEYS")
printf '%s' 'bad"secret' >"$STUB_KV/$(printf '%s' "$KV_API_SECRET" | tr / %)"
if "$CONFIGS" >/dev/null 2>&1; then
  fail "configs accepted a secret with a double quote"
fi
[[ "$(cat "$LIVEKIT_KEYS")" == "$KEYS_BEFORE" ]] || fail "refused secret reached the key file"
printf '%s' "$API_SECRET" >"$STUB_KV/$(printf '%s' "$KV_API_SECRET" | tr / %)"

# The key file is never left readable by others, also when an older one was.
chmod 644 "$LIVEKIT_KEYS"
"$CONFIGS" >/dev/null
[[ "$(file_mode "$LIVEKIT_KEYS")" == 640 ]] || fail "re-render left the key file with mode $(file_mode "$LIVEKIT_KEYS")"

# Without livekit.yaml nothing is written.
mv "$LIVEKIT_CFG" "$TEST_DIR/cfg.away"
rm "$LIVEKIT_KEYS"
if "$CONFIGS" >/dev/null 2>&1; then
  fail "configs succeeded without livekit.yaml"
fi
[[ ! -e "$LIVEKIT_KEYS" ]] || fail "key file written without livekit.yaml"
mv "$TEST_DIR/cfg.away" "$LIVEKIT_CFG"

if compgen -G "$LIVEKIT_CONF_DIR/*.tmp.*" >/dev/null; then
  fail "temporary files left in $LIVEKIT_CONF_DIR"
fi

# Upgrade from a POC build whose setup wrote node_ip into the livekit.yaml conffile: the preinst moves the value to
# livekit.env and, when node_ip was the only change, restores the file dpkg recorded, so that an upgrade without a
# terminal replaces the conffile without asking.
MIGRATE_DIR="$TEST_DIR/migrate"
sed -n '/^_migrate_node_ip() {$/,/^}$/p' "$PKGBUILD" >"$TEST_DIR/migrate.sh"
grep -q '^_migrate_node_ip() {$' "$TEST_DIR/migrate.sh" || fail "_migrate_node_ip not found in $PKGBUILD"
grep -Eq "^  _migrate_node_ip /etc/carbonio/videoserver carbonio-videoserver-confs-ce\$" "$PKGBUILD" || fail "preinst does not migrate carbonio-videoserver-confs-ce"
OLD_SHIPPED="$TEST_DIR/old-shipped.yaml"
awk '{ print } $0 == "rtc:" { print "  node_ip: \"\"" }' "$SHIPPED_CFG" >"$OLD_SHIPPED"
export STUB_CONFS_PKG=carbonio-videoserver-confs-ce STUB_CONFFILE="$MIGRATE_DIR/livekit.yaml"
STUB_CONFFILE_MD5=$(md5sum <"$OLD_SHIPPED" | cut -d ' ' -f 1)
export STUB_CONFFILE_MD5

migrate() {
  sh -c '. "$1"; _migrate_node_ip "$2" "$3"' sh "$TEST_DIR/migrate.sh" "$MIGRATE_DIR" carbonio-videoserver-confs-ce
}

conffile_prompts() {
  [[ "$(md5sum <"$MIGRATE_DIR/livekit.yaml" | cut -d ' ' -f 1)" != "$STUB_CONFFILE_MD5" ]]
}

reset_migrate() {
  rm -rf "$MIGRATE_DIR"
  mkdir "$MIGRATE_DIR"
  sed "s|^  node_ip: \"\"\$|$1|" "$OLD_SHIPPED" >"$MIGRATE_DIR/livekit.yaml"
}

for EDITED in '  node_ip: "192.168.1.10"' '  node_ip: 192.168.1.10' "  node_ip: '192.168.1.10'" '  node_ip: "192.168.1.10" # NAT'; do
  reset_migrate "$EDITED"
  migrate || fail "migration failed for $EDITED"
  assert_line "$MIGRATE_DIR/livekit.env" 'NODE_IP=192.168.1.10'
  [[ "$(file_mode "$MIGRATE_DIR/livekit.env")" == 644 ]] || fail "migrated livekit.env has mode $(file_mode "$MIGRATE_DIR/livekit.env")"
  cmp -s "$MIGRATE_DIR/livekit.yaml" "$OLD_SHIPPED" || fail "livekit.yaml not restored for $EDITED"
  ! conffile_prompts || fail "an upgrade would prompt for $EDITED"
done
LIVEKIT_ENV_MIGRATED=$(cat "$MIGRATE_DIR/livekit.env")
LIVEKIT_ENV="$MIGRATE_DIR/livekit.env" LIVEKIT_CONF_DIR="$MIGRATE_DIR" "$CONFIGS" >/dev/null
[[ "$(cat "$MIGRATE_DIR/livekit.env")" == "$LIVEKIT_ENV_MIGRATED" ]] || fail "setup rewrote the migrated livekit.env"
migrate || fail "second migration failed"
[[ "$(cat "$MIGRATE_DIR/livekit.env")" == "$LIVEKIT_ENV_MIGRATED" ]] || fail "second migration changed livekit.env"
cmp -s "$MIGRATE_DIR/livekit.yaml" "$OLD_SHIPPED" || fail "second migration changed livekit.yaml"

# An existing livekit.env is never overwritten by the migration.
reset_migrate '  node_ip: "192.168.1.10"'
printf 'NODE_IP=198.51.100.1\n' >"$MIGRATE_DIR/livekit.env"
migrate || fail "migration failed with an existing livekit.env"
assert_line "$MIGRATE_DIR/livekit.env" 'NODE_IP=198.51.100.1'
[[ "$(wc -l <"$MIGRATE_DIR/livekit.env")" -eq 1 ]] || fail "migration rewrote an existing livekit.env"
! conffile_prompts || fail "an upgrade would prompt with an existing livekit.env"

# An administrator change besides node_ip keeps the normal conffile treatment: the file is left as it is.
reset_migrate '  node_ip: "192.168.1.10"'
sed -i.bak 's/^  level: info$/  level: debug/' "$MIGRATE_DIR/livekit.yaml"
grep -q '^  level: debug$' "$MIGRATE_DIR/livekit.yaml" || fail "test setup: logging level not edited"
cp "$MIGRATE_DIR/livekit.yaml" "$TEST_DIR/admin.yaml"
migrate || fail "migration failed on an administrator-edited livekit.yaml"
cmp -s "$MIGRATE_DIR/livekit.yaml" "$TEST_DIR/admin.yaml" || fail "migration changed an administrator-edited livekit.yaml"
assert_line "$MIGRATE_DIR/livekit.env" 'NODE_IP=192.168.1.10'
conffile_prompts || fail "an administrator edit would be overwritten without asking"

# Nothing to migrate: shipped files of any release, no file at all, no dpkg record.
for EDITED in '  node_ip: ""' '  node_ip:' '  # node_ip: "192.168.1.10"' '  node_ip: "not-an-ip"'; do
  reset_migrate "$EDITED"
  cp "$MIGRATE_DIR/livekit.yaml" "$TEST_DIR/before.yaml"
  migrate || fail "migration failed for $EDITED"
  [[ ! -e "$MIGRATE_DIR/livekit.env" ]] || fail "livekit.env created from $EDITED"
  cmp -s "$MIGRATE_DIR/livekit.yaml" "$TEST_DIR/before.yaml" || fail "livekit.yaml changed for $EDITED"
done
rm -rf "$MIGRATE_DIR"
mkdir "$MIGRATE_DIR"
cp "$SHIPPED_CFG" "$MIGRATE_DIR/livekit.yaml"
migrate || fail "migration failed on the current shipped file"
cmp -s "$MIGRATE_DIR/livekit.yaml" "$SHIPPED_CFG" || fail "migration changed the current shipped file"
rm "$MIGRATE_DIR/livekit.yaml"
migrate || fail "migration failed without livekit.yaml"
[[ -z "$(ls -A "$MIGRATE_DIR")" ]] || fail "migration created files without livekit.yaml"
reset_migrate '  node_ip: "192.168.1.10"'
cp "$MIGRATE_DIR/livekit.yaml" "$TEST_DIR/before.yaml"
STUB_CONFFILE_MD5='' migrate || fail "migration failed without a dpkg record"
cmp -s "$MIGRATE_DIR/livekit.yaml" "$TEST_DIR/before.yaml" || fail "livekit.yaml changed without a dpkg record"
assert_line "$MIGRATE_DIR/livekit.env" 'NODE_IP=192.168.1.10'
if compgen -G "$MIGRATE_DIR/*.dpkg-tmp" >/dev/null; then
  fail "temporary files left in $MIGRATE_DIR"
fi

# The postinst raises the UDP buffer limits to the packaged values and never lowers a value the administrator raised.
SYSCTL_CONF="$REPO_ROOT/videoserver/videoserver/60-carbonio-videoserver.conf"
sed -n '/^_raise_sysctl_limits() {$/,/^}$/p' "$PKGBUILD" >"$TEST_DIR/sysctl.sh"
grep -q '^_raise_sysctl_limits() {$' "$TEST_DIR/sysctl.sh" || fail "_raise_sysctl_limits not found in $PKGBUILD"
for FN in postinst__apt postinst__yum; do
  sed -n "/^$FN() {\$/,/^}\$/p" "$PKGBUILD" | grep -Fxq '  _raise_sysctl_limits /usr/lib/sysctl.d/60-carbonio-videoserver.conf' ||
    fail "$FN does not raise the sysctl limits"
done
! grep -Eq 'sysctl( -[a-z])* -p' "$PKGBUILD" || fail "a scriptlet still loads the whole sysctl file"
export STUB_SYSCTL="$TEST_DIR/sysctl"
cat >"$TEST_DIR/bin/sysctl" <<'STUB'
#!/bin/sh
case "$1 $2" in
  "-n "*) [ -f "$STUB_SYSCTL/$2" ] && cat "$STUB_SYSCTL/$2" ;;
  "-q -w") printf '%s\n' "$3" >>"$STUB_SYSCTL/writes" && printf '%s\n' "${3#*=}" >"$STUB_SYSCTL/${3%%=*}" ;;
  *) printf 'unexpected: %s\n' "$*" >>"$STUB_SYSCTL/writes"; exit 2 ;;
esac
STUB
chmod +x "$TEST_DIR/bin/sysctl"

raise_sysctl() {
  rm -rf "$STUB_SYSCTL"
  mkdir "$STUB_SYSCTL"
  touch "$STUB_SYSCTL/writes"
  if [[ -n "$1" ]]; then printf '%s\n' "$1" >"$STUB_SYSCTL/net.core.rmem_max"; fi
  if [[ -n "$2" ]]; then printf '%s\n' "$2" >"$STUB_SYSCTL/net.core.wmem_max"; fi
  sh -c '. "$1"; _raise_sysctl_limits "$2"' sh "$TEST_DIR/sysctl.sh" "${3:-$SYSCTL_CONF}" 2>"$TEST_DIR/sysctl.err" ||
    fail "_raise_sysctl_limits failed"
  [[ ! -s "$TEST_DIR/sysctl.err" ]] || fail "_raise_sysctl_limits wrote to stderr: $(cat "$TEST_DIR/sysctl.err")"
}

assert_sysctl() {
  [[ "$(cat "$STUB_SYSCTL/net.core.rmem_max" 2>/dev/null)" == "$1" ]] || fail "rmem_max is '$(cat "$STUB_SYSCTL/net.core.rmem_max" 2>/dev/null)', expected '$1'"
  [[ "$(cat "$STUB_SYSCTL/net.core.wmem_max" 2>/dev/null)" == "$2" ]] || fail "wmem_max is '$(cat "$STUB_SYSCTL/net.core.wmem_max" 2>/dev/null)', expected '$2'"
  [[ "$(cat "$STUB_SYSCTL/writes")" == "$3" ]] || fail "sysctl writes were '$(cat "$STUB_SYSCTL/writes")', expected '$3'"
}

raise_sysctl 212992 212992
assert_sysctl 16777216 16777216 $'net.core.rmem_max=16777216\nnet.core.wmem_max=16777216'
raise_sysctl 33554432 67108864
assert_sysctl 33554432 67108864 ''
raise_sysctl 16777216 1048576
assert_sysctl 16777216 16777216 'net.core.wmem_max=16777216'
raise_sysctl not-a-number 212992
assert_sysctl not-a-number 16777216 'net.core.wmem_max=16777216'
raise_sysctl '' ''
assert_sysctl '' '' ''
raise_sysctl 212992 212992 "$TEST_DIR/missing.conf"
assert_sysctl 212992 212992 ''

echo "carbonio-videoserver-configs: all tests passed"

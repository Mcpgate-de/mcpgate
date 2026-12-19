#!/usr/bin/env bash
# mcpgate blue/green update: a new release without downtime.
#
# The idle colour gets the new image. The proxy switches to it only after it
# is healthy on the new version. The old colour stops after a drain. If the
# new colour does not get healthy, the old colour stays active.
#
# Usage, from anywhere (the install directory is the parent of bluegreen/):
#   bluegreen/update.sh            update to the newest release of the channel
#   bluegreen/update.sh --force    also take a release that failed or was rolled back
#   bluegreen/update.sh rollback   switch back to the other colour and its image
#   bluegreen/update.sh status     show the colours and the last result
#
# Settings: environment variables, or KEY=value lines in bluegreen/update.env
# (read before each run; the environment wins). See OPERATIONS.md, "Updates without downtime".
#   MCPGATE_CHANNEL        stable (default) or edge
#   MCPGATE_IMAGE          stable image (default docker.io/mcpgate/mcpgate:latest)
#   MCPGATE_COSIGN_KEY     key file or URL (default https://mcpgate.de/cosign.pub)
#   MCPGATE_CI_KEY_FILE    edge only: file with the CI key (default bluegreen/state/ci_key)
#   MCPGATE_BG_PROXY       caddy (default) or nginx: the form of the switch file
#   MCPGATE_BG_PROXY_FILE  switch file (default bluegreen/active.caddy)
#   MCPGATE_BG_RELOAD      command that reloads the proxy (required)
#   MCPGATE_BG_CHECK_URL   optional public /health URL, checked after the switch
#   MCPGATE_BG_DRAIN       seconds before the old colour stops (default 30)
#   MCPGATE_BG_WAIT        seconds the new colour has to get healthy (default 180)
#   MCPGATE_BG_METRIC_FILE optional node-exporter textfile (*.prom)
#   MCPGATE_BLUE_PORT / MCPGATE_GREEN_PORT   host ports (default 8642 / 8643)
#
# Needs: docker with compose 2.24+, curl, cosign; for edge also jq or python3.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
MCPGATE_DIR=${MCPGATE_DIR:-$(dirname "$HERE")}
cd "$MCPGATE_DIR"

# KEY=value lines, as in a systemd EnvironmentFile: not run as shell code.
# A variable that is already set in the environment wins.
CONFIG=${MCPGATE_BG_CONFIG:-$MCPGATE_DIR/bluegreen/update.env}
if [ -f "$CONFIG" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in MCPGATE_*=*) ;; *) continue ;; esac
    key=${line%%=*}
    val=${line#*=}
    case "$key" in *[!A-Z0-9_]*) continue ;; esac
    case "$val" in \"*\") val=${val#\"}; val=${val%\"} ;; \'*\') val=${val#\'}; val=${val%\'} ;; esac
    [ -n "${!key+x}" ] || export "$key=$val"
  done < "$CONFIG"
fi

CHANNEL=${MCPGATE_CHANNEL:-stable}
IMAGE=${MCPGATE_IMAGE:-docker.io/mcpgate/mcpgate:latest}
COSIGN_KEY=${MCPGATE_COSIGN_KEY:-https://mcpgate.de/cosign.pub}
ACCESS_URL=${MCPGATE_ACCESS_URL:-https://api.mcpgate.de}
STATE_DIR=${MCPGATE_BG_STATE_DIR:-$MCPGATE_DIR/bluegreen/state}
CI_KEY_FILE=${MCPGATE_CI_KEY_FILE:-$STATE_DIR/ci_key}
BG_FILE=${MCPGATE_BG_FILE:-bluegreen/docker-compose.bluegreen.yaml}
COMPOSE_FILES=${MCPGATE_BG_COMPOSE_FILES:-docker-compose.yaml:$BG_FILE}
PROXY=${MCPGATE_BG_PROXY:-caddy}
PROXY_FILE=${MCPGATE_BG_PROXY_FILE:-$MCPGATE_DIR/bluegreen/active.caddy}
RELOAD=${MCPGATE_BG_RELOAD:-}
CHECK_URL=${MCPGATE_BG_CHECK_URL:-}
DRAIN=${MCPGATE_BG_DRAIN:-30}
WAIT=${MCPGATE_BG_WAIT:-180}
METRIC_FILE=${MCPGATE_BG_METRIC_FILE:-}
POLL=4 # /health limits fast polling; every 4 s stays below the limit.

# The ports come from the environment or from .env, as for Compose.
env_value() {
  [ -f .env ] || return 0
  sed -n "s/^$1=//p" .env | tail -n 1 | tr -d '"'"'"' \r'
}
BLUE_PORT=${MCPGATE_BLUE_PORT:-$(env_value MCPGATE_BLUE_PORT)}
GREEN_PORT=${MCPGATE_GREEN_PORT:-$(env_value MCPGATE_GREEN_PORT)}
BLUE_PORT=${BLUE_PORT:-8642}
GREEN_PORT=${GREEN_PORT:-8643}
export MCPGATE_BLUE_PORT=$BLUE_PORT MCPGATE_GREEN_PORT=$GREEN_PORT

CF=()
IFS=: read -r -a _files <<< "$COMPOSE_FILES"
for _f in "${_files[@]}"; do CF+=(-f "$_f"); done

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
compose() { docker compose "${CF[@]}" "$@"; }
svc() { if [ "$1" = blue ]; then echo mcpgate; else echo mcpgate-green; fi; }
port() { if [ "$1" = blue ]; then echo "$BLUE_PORT"; else echo "$GREEN_PORT"; fi; }
other() { if [ "$1" = blue ]; then echo green; else echo blue; fi; }

# --- state -----------------------------------------------------------------

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"
STATE=$STATE_DIR/state

state_get() { [ -f "$STATE" ] && sed -n "s/^$1=//p" "$STATE" | tail -n 1 || true; }

ACTIVE=$(state_get active)
ACTIVE=${ACTIVE:-blue}
SKIP=$(state_get skip_image)

state_write() { # result message
  local tmp="$STATE.tmp"
  {
    echo "active=$ACTIVE"
    echo "skip_image=$SKIP"
    echo "last_run=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "last_result=$1"
    echo "last_message=$2"
  } > "$tmp"
  mv "$tmp" "$STATE"
}

metric() { # 0 ok or unchanged, 1 failed, 2 new colour not healthy (old colour kept)
  [ -n "$METRIC_FILE" ] || return 0
  {
    echo "# HELP mcpgate_bluegreen_last_result 0 ok or unchanged, 1 failed, 2 new colour not healthy (old colour kept)"
    echo "# TYPE mcpgate_bluegreen_last_result gauge"
    echo "mcpgate_bluegreen_last_result $1"
    echo "# TYPE mcpgate_bluegreen_last_run_timestamp_seconds gauge"
    echo "mcpgate_bluegreen_last_run_timestamp_seconds $(date +%s)"
    echo "# TYPE mcpgate_bluegreen_active_colour gauge"
    echo "mcpgate_bluegreen_active_colour{colour=\"$ACTIVE\"} 1"
  } > "$METRIC_FILE.tmp"
  mv "$METRIC_FILE.tmp" "$METRIC_FILE"
}

DONE=""
STARTED=""
finish() { # result code message
  DONE=1
  state_write "$1" "$3"
  metric "$2"
  log "$3"
}

TMP=""
REG_CONFIG=""
# Any other exit after the start records a failure. The active colour is
# only changed after a switch, so the state names the colour that serves.
on_exit() {
  local rc=$?
  if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
  if [ "$rc" -ne 0 ] && [ -n "$STARTED" ] && [ -z "$DONE" ]; then
    finish failed 1 "failed (exit $rc); $ACTIVE stays active"
  fi
}
trap on_exit EXIT

# --- compose file: one pinned image per colour -----------------------------

pinned() {
  awk -v m="# bluegreen:$1" 'index($0, m) { for (i = 1; i <= NF; i++) if ($i == "image:") { print $(i + 1); exit } }' "$BG_FILE"
}

pin() { # colour ref
  local m="# bluegreen:$1"
  [ -n "$(pinned "$1")" ] || { log "no image line with '$m' in $BG_FILE"; return 1; }
  awk -v m="$m" -v r="$2" '
    index($0, m) { match($0, /^ */); print substr($0, 1, RLENGTH) "image: " r " " m; next }
    { print }' "$BG_FILE" > "$BG_FILE.tmp"
  # Write in place: the file keeps its owner and mode.
  cat "$BG_FILE.tmp" > "$BG_FILE"
  rm -f "$BG_FILE.tmp"
}

# --- health ----------------------------------------------------------------

# Prints "<status> <version>" of the colour on PORT, or "down -".
health() {
  local out st ver
  out=$(curl -s --max-time 3 "$1" 2>/dev/null) || out=""
  st=$(printf '%s' "$out" | grep -o '"status" *: *"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/') || true
  ver=$(printf '%s' "$out" | grep -o '"version" *: *"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/') || true
  echo "${st:-down} ${ver:--}"
}

wait_healthy() { # url version seconds
  local h end=$(( $(date +%s) + $3 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    h=$(health "$1")
    if [ "${h%% *}" = healthy ] && { [ -z "$2" ] || [ "${h#* }" = "$2" ]; }; then
      return 0
    fi
    sleep "$POLL"
  done
  log "last answer of $1: $h"
  return 1
}

# --- proxy -----------------------------------------------------------------

write_proxy() { # colour
  # Write in place: a single-file bind mount keeps seeing the file.
  case "$PROXY" in
    caddy) printf 'reverse_proxy 127.0.0.1:%s\n' "$(port "$1")" > "$PROXY_FILE" ;;
    nginx) printf 'proxy_pass http://mcpgate_%s;\n' "$1" > "$PROXY_FILE" ;;
    *) log "MCPGATE_BG_PROXY must be caddy or nginx"; return 1 ;;
  esac
}

switch_to() { # colour
  write_proxy "$1"
  if ! sh -c "$RELOAD" > "$TMP/reload.log" 2>&1; then
    log "the proxy reload failed:"
    tail -n 5 "$TMP/reload.log"
    return 1
  fi
}

# --- images ----------------------------------------------------------------

label_version() {
  local v
  v=$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$1" 2>/dev/null) || v=""
  case "$v" in "<no value>") v="" ;; esac
  echo "${v#v}"
}

running_image_is() { # colour ref
  local cid
  cid=$(compose ps -q "$(svc "$1")" 2>/dev/null) || return 1
  [ -n "$cid" ] || return 1
  [ "$(docker inspect --format '{{.Image}}' "$cid")" = "$(docker image inspect --format '{{.Id}}' "$2")" ]
}

# Docker Hub keeps "mcpgate/mcpgate"; RepoDigests may or may not carry docker.io/.
norm_repo() { local r=${1#docker.io/}; r=${r#index.docker.io/}; echo "${r#library/}"; }

resolve_stable() {
  local base last repo line
  docker pull -q "$IMAGE" > /dev/null
  base=${IMAGE%@*}
  last=${base##*/}
  case "$last" in *:*) repo=${base%:*} ;; *) repo=$base ;; esac
  if [ "$base" != "$IMAGE" ]; then REF=$IMAGE; return 0; fi
  line=$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$IMAGE" |
    while read -r d; do
      [ -n "$d" ] || continue
      [ "$(norm_repo "${d%@*}")" = "$(norm_repo "$repo")" ] && { echo "$d"; break; }
    done)
  [ -n "$line" ] || { log "no digest for $IMAGE"; return 1; }
  REF="$repo@${line#*@}"
}

json_field() { # file key: a top-level string
  if command -v jq > /dev/null; then jq -r --arg k "$2" '.[$k] // empty' "$1"
  else python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]) or "")' "$1" "$2"; fi
}

# Writes registry, username and password of the first granted target to
# three files. Nothing goes to the screen.
json_login() { # answer dir
  if command -v jq > /dev/null; then
    jq -r '[.results[] | select(.status == 200)][0] | .registry, .username, .password' "$1" > "$2/login"
  else
    python3 -c 'import json,sys
r=[x for x in json.load(open(sys.argv[1]))["results"] if x.get("status")==200][0]
print(r["registry"]); print(r["username"]); print(r["password"])' "$1" > "$2/login"
  fi
}

access_call() { # method path body out -> http code
  local code
  if [ "$1" = POST ]; then
    code=$(curl -sS -o "$4" -w '%{http_code}' -X POST -H "@$TMP/header" -H "Content-Type: application/json" --data "$3" "$ACCESS_URL$2") || code=000
  else
    code=$(curl -sS -o "$4" -w '%{http_code}' -H "@$TMP/header" "$ACCESS_URL$2") || code=000
  fi
  echo "$code"
}

access_error() {
  case "$1" in
    401) echo "the CI key was refused; set up CI access again in your gateway" ;;
    410) echo "the license has ended or was revoked" ;;
    503) echo "the license service offers no access now" ;;
    000) echo "the license service is not reachable; the running gateway is not affected" ;;
    *) echo "the license service answered HTTP $1" ;;
  esac
}

resolve_edge() {
  local code img dig
  command -v jq > /dev/null || command -v python3 > /dev/null || { log "edge needs jq or python3"; return 1; }
  [ -s "$CI_KEY_FILE" ] || { log "edge needs the CI key in $CI_KEY_FILE (Admin > Subscription > Updates and access)"; return 1; }
  case "$ACCESS_URL" in https://*) ;; *) log "MCPGATE_ACCESS_URL must start with https://"; return 1 ;; esac
  # The key goes to curl in a file, never on a command line.
  printf 'X-CI-Key: %s\n' "$(tr -d ' \r\n' < "$CI_KEY_FILE")" > "$TMP/header"
  code=$(access_call GET "/access/latest?channel=edge" "" "$TMP/latest.json")
  [ "$code" = 200 ] || { log "edge: $(access_error "$code")"; return 1; }
  img=$(json_field "$TMP/latest.json" image)
  dig=$(json_field "$TMP/latest.json" digest)
  EDGE_TAG=$(json_field "$TMP/latest.json" tag)
  [ -n "$img" ] && [ -n "$dig" ] || { log "edge: no image or digest in the answer"; return 1; }
  REF="$img@$dig"
}

edge_pull() {
  local code reg usr
  code=$(access_call POST /access/token '{"targets":["channel:edge"]}' "$TMP/token.json")
  [ "$code" = 200 ] || { log "edge: $(access_error "$code")"; return 1; }
  json_login "$TMP/token.json" "$TMP"
  rm -f "$TMP/token.json"
  reg=$(sed -n 1p "$TMP/login")
  usr=$(sed -n 2p "$TMP/login")
  # A private Docker config for this run only; it goes away with $TMP.
  REG_CONFIG="$TMP/docker"
  mkdir -p "$REG_CONFIG"
  sed -n 3p "$TMP/login" | DOCKER_CONFIG="$REG_CONFIG" docker login "$reg" -u "$usr" --password-stdin > /dev/null 2>&1
  rm -f "$TMP/login"
  DOCKER_CONFIG="$REG_CONFIG" docker pull -q "$REF" > /dev/null
}

verify() {
  if [ "${MCPGATE_BG_VERIFY:-on}" = off ]; then
    log "signature check is off (MCPGATE_BG_VERIFY=off)"
    return 0
  fi
  command -v cosign > /dev/null || { log "cosign is not installed (https://docs.sigstore.dev/cosign/)"; return 1; }
  local ok=1
  if [ -n "$REG_CONFIG" ]; then
    DOCKER_CONFIG="$REG_CONFIG" cosign verify --key "$COSIGN_KEY" "$REF" > /dev/null 2> "$TMP/verify.err" || ok=0
  else
    cosign verify --key "$COSIGN_KEY" "$REF" > /dev/null 2> "$TMP/verify.err" || ok=0
  fi
  if [ "$ok" = 0 ]; then
    log "signature check failed for $REF:"
    tail -n 5 "$TMP/verify.err"
    return 1
  fi
}

# --- the switch ------------------------------------------------------------

# Start colour NEW on REF, wait, switch, drain, stop the old colour.
# On failure the old colour stays active and REF is not tried again.
roll_to() { # new ref want
  local new=$1 old=$ACTIVE h
  log "starting $new on $2${3:+ (version $3)}"
  pin "$new" "$2"
  compose up -d --no-deps "$(svc "$new")" > /dev/null 2>&1
  if ! wait_healthy "http://127.0.0.1:$(port "$new")/health" "$3" "$WAIT"; then
    compose stop "$(svc "$new")" > /dev/null 2>&1 || true
    SKIP=$2
    finish unhealthy 2 "$new did not get healthy${3:+ on $3} in ${WAIT}s; $old stays active"
    exit 1
  fi
  if ! switch_to "$new"; then
    write_proxy "$old" || true
    compose stop "$(svc "$new")" > /dev/null 2>&1 || true
    finish failed 1 "the proxy reload failed; $old stays active"
    exit 1
  fi
  if [ -n "$CHECK_URL" ] && [ -n "$3" ] && ! wait_healthy "$CHECK_URL" "$3" 40; then
    switch_to "$old"
    compose stop "$(svc "$new")" > /dev/null 2>&1 || true
    SKIP=$2
    finish unhealthy 2 "$CHECK_URL did not show $3 after the switch; switched back to $old"
    exit 1
  fi
  ACTIVE=$new
  state_write switching "switched to $new; $old drains for ${DRAIN}s"
  log "switched to $new; $old drains for ${DRAIN}s"
  sleep "$DRAIN"
  compose stop "$(svc "$old")" > /dev/null 2>&1 || true
  h=$(health "http://127.0.0.1:$(port "$new")/health")
  finish ok 0 "$new active (${h#* })"
}

status() {
  local c
  echo "install dir: $MCPGATE_DIR"
  echo "active:      $ACTIVE"
  for c in blue green; do
    printf '%-6s port %s  %s  image %s\n' "$c" "$(port "$c")" "$(health "http://127.0.0.1:$(port "$c")/health")" "$(pinned "$c")"
  done
  [ -f "$STATE" ] && sed -n -E 's/^(skip_image|last_[a-z]+)=/\1: /p' "$STATE"
  return 0
}

# --- main ------------------------------------------------------------------

CMD=update
FORCE=""
for arg in "$@"; do
  case "$arg" in
    update | rollback | status) CMD=$arg ;;
    --force) FORCE=1 ;;
    -h | --help) sed -n '2,32p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

[ -f "$BG_FILE" ] || { log "$BG_FILE not found in $MCPGATE_DIR"; exit 2; }
if [ "$CMD" = status ]; then status; exit 0; fi
[ -n "$RELOAD" ] || { log "set MCPGATE_BG_RELOAD to the command that reloads your proxy"; exit 2; }

if command -v flock > /dev/null; then
  exec 9> "$STATE_DIR/lock"
  flock -n 9 || { log "another update runs"; exit 0; }
fi

STARTED=1
TMP=$(mktemp -d)
chmod 700 "$TMP"
IDLE=$(other "$ACTIVE")
# First run: the switch file points at the colour that runs now.
[ -s "$PROXY_FILE" ] || write_proxy "$ACTIVE"

if [ "$CMD" = rollback ]; then
  REF=$(pinned "$IDLE")
  docker image inspect "$REF" > /dev/null 2>&1 || { finish failed 1 "the image of $IDLE ($REF) is not on this host"; exit 1; }
  FROM=$(pinned "$ACTIVE")
  SKIP=$FROM
  roll_to "$IDLE" "$REF" "$(label_version "$REF")"
  log "$FROM is skipped until a newer release, or until a run with --force"
  exit 0
fi

EDGE_TAG=""
if [ "$CHANNEL" = edge ]; then resolve_edge
elif [ "$CHANNEL" = stable ]; then resolve_stable
else log "MCPGATE_CHANNEL must be stable or edge"; exit 2; fi

if [ "$(pinned "$ACTIVE")" = "$REF" ] && running_image_is "$ACTIVE" "$REF"; then
  finish unchanged 0 "$ACTIVE runs $REF; nothing to do"
  exit 0
fi
if [ -z "$FORCE" ] && [ "$REF" = "$SKIP" ]; then
  finish skipped 0 "$REF failed or was rolled back before; run with --force to try it again"
  exit 0
fi

[ "$CHANNEL" = edge ] && edge_pull
if running_image_is "$ACTIVE" "$REF"; then
  # The image runs already (first run): only pin it.
  pin "$ACTIVE" "$REF"
  finish unchanged 0 "$ACTIVE runs $REF; pinned it"
  exit 0
fi
verify

WANT=$(label_version "$REF")
[ -n "$WANT" ] || WANT=${EDGE_TAG#v}
[ -n "$WANT" ] || log "the image has no version label; waiting for healthy only"
SKIP=""
roll_to "$IDLE" "$REF" "$WANT"

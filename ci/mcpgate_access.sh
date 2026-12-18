# Registry logins for private base images: the edge channel and modules.
#
# Sourced by the CI template (`. ci/mcpgate_access.sh`). It does nothing
# unless the variable MCPGATE_CI_KEY is set and the job needs a private
# image: MCPGATE_CHANNEL=edge, or module names in MCPGATE_MODULES.
#
# MCPGATE_CI_KEY is set by your gateway (Admin > Subscription > Updates and
# access > Set up CI access). Do not copy it anywhere else.
#
# The license service answers with a read-only login per target that lives
# at most one day. Each login goes into its own Docker config directory
# outside the project, because Docker keeps one login per registry host and
# the edge image and a module image can share a host. Nothing is printed.
#
# Functions:
#   mcpgate_access_login        get the logins (call once)
#   mcpgate_access_config IMG   print the Docker config dir for image IMG
#   mcpgate_access_pull_bases   pull every private image the Dockerfile names
#   mcpgate_access_logout       delete the logins

MCPGATE_ACCESS_URL="${MCPGATE_ACCESS_URL:-https://api.mcpgate.de}"
MCPGATE_CHANNEL="${MCPGATE_CHANNEL:-stable}"
MCPGATE_MODULES="${MCPGATE_MODULES:-}"
MCPGATE_ACCESS_DIR=""
# 1 when the job needs a private base but has no CI key. The key is a
# protected variable, so a pipeline on an unprotected branch has none.
MCPGATE_ACCESS_SKIPPED=""

mcpgate_access_needed() {
  [ "$MCPGATE_CHANNEL" != "stable" ] && return 0
  [ -n "$MCPGATE_MODULES" ] && return 0
  return 1
}

mcpgate_access_login() {
  if ! mcpgate_access_needed; then
    echo "mcpgate access: not needed (channel stable, no modules)"
    return 0
  fi
  if [ -z "${MCPGATE_CI_KEY:-}" ]; then
    MCPGATE_ACCESS_SKIPPED=1
    echo "mcpgate access: no MCPGATE_CI_KEY in this pipeline (it is only on protected branches and tags)"
    return 0
  fi
  case "$MCPGATE_ACCESS_URL" in
    https://*) ;;
    *) echo "mcpgate access: MCPGATE_ACCESS_URL must start with https://"; return 1 ;;
  esac
  command -v curl > /dev/null && command -v jq > /dev/null || apk add --no-cache -q curl jq > /dev/null
  MCPGATE_ACCESS_DIR=$(mktemp -d)
  chmod 0700 "$MCPGATE_ACCESS_DIR"
  answer="$MCPGATE_ACCESS_DIR/answer.json"
  # The key goes to curl in a file, not on its command line.
  printf 'X-CI-Key: %s\n' "$MCPGATE_CI_KEY" > "$MCPGATE_ACCESS_DIR/header"
  set -f
  # shellcheck disable=SC2086
  body=$(jq -cn --arg c "$MCPGATE_CHANNEL" --args '{targets: ((if $c == "stable" then [] else ["channel:" + $c] end) + ($ARGS.positional | map("module:" + .)))}' $MCPGATE_MODULES)
  set +f
  code=$(curl -sS -o "$answer" -w '%{http_code}' -X POST "$MCPGATE_ACCESS_URL/access/token" \
    -H "Content-Type: application/json" -H "@$MCPGATE_ACCESS_DIR/header" \
    --data "$body") || code=000
  rm -f "$MCPGATE_ACCESS_DIR/header"
  [ "$code" = "200" ] || { rm -f "$answer"; mcpgate_access_logout; }
  case "$code" in
    200) ;;
    401) echo "mcpgate access: the CI key was refused. Set up CI access again in your gateway."; return 1 ;;
    410) echo "mcpgate access: the license has ended or was revoked."; return 1 ;;
    503) echo "mcpgate access: the license service offers no CI access now."; return 1 ;;
    000) echo "mcpgate access: the license service is not reachable. Your running gateway is not affected."; return 1 ;;
    *) echo "mcpgate access: the license service answered HTTP $code."; return 1 ;;
  esac
  failed=0
  i=0
  for row in $(jq -c '.results[] | {t: .target, s: .status, e: (.error // "")} | @base64' -r "$answer"); do
    line=$(echo "$row" | base64 -d)
    t=$(echo "$line" | jq -r .t)
    s=$(echo "$line" | jq -r .s)
    if [ "$s" != "200" ]; then
      echo "mcpgate access: $t refused (HTTP $s: $(echo "$line" | jq -r .e))"
      failed=1
      continue
    fi
    dir="$MCPGATE_ACCESS_DIR/$i"
    mkdir -p "$dir"
    jq --arg t "$t" '.results[] | select(.target == $t)
      | {image: .image, auths: {(.registry): {auth: ((.username + ":" + .password) | @base64)}}}' \
      "$answer" > "$dir/login.json"
    jq '{auths: .auths}' "$dir/login.json" > "$dir/config.json"
    jq -r '.image' "$dir/login.json" > "$dir/image"
    rm -f "$dir/login.json"
    echo "mcpgate access: $t ok"
    i=$((i + 1))
  done
  rm -f "$answer"
  return $failed
}

# The config dir whose image path is a prefix of IMG; empty if none.
mcpgate_access_config() {
  [ -n "$MCPGATE_ACCESS_DIR" ] || return 0
  img="${1%%@*}"
  case "${img##*/}" in *:*) img="${img%:*}" ;; esac
  for dir in "$MCPGATE_ACCESS_DIR"/*/; do
    [ -f "$dir/image" ] || continue
    prefix=$(cat "$dir/image")
    case "$img" in
      "$prefix" | "$prefix"/*) echo "${dir%/}"; return 0 ;;
    esac
  done
}

# Pull each image that an `ARG ...=<image>` line of the Dockerfile names and
# that a login covers, with that login only.
mcpgate_access_pull_bases() {
  [ -n "$MCPGATE_ACCESS_DIR" ] || return 0
  for img in $(tr -d '\r' < Dockerfile | sed -n 's/^ARG [A-Za-z0-9_]*="\{0,1\}\([a-z0-9.:-]*\/[^"]*@sha256:[0-9a-f]*\)"\{0,1\}$/\1/p'); do
    cfg=$(mcpgate_access_config "$img")
    [ -n "$cfg" ] || continue
    DOCKER_CONFIG="$cfg" docker pull -q "$img" > /dev/null
    echo "mcpgate access: pulled ${img%%@*}"
  done
}

mcpgate_access_logout() {
  [ -n "$MCPGATE_ACCESS_DIR" ] && rm -rf "$MCPGATE_ACCESS_DIR"
  MCPGATE_ACCESS_DIR=""
}

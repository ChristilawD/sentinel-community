#!/bin/sh
# Sentinel — battery-backed homelab watchdog.
#
# Checks LAN hosts (ping / HTTP) on an interval and sends an ntfy
# notification only when a target changes state: DOWN after
# FAIL_THRESHOLD consecutive failures, back UP on the first success.
# No repeat alerts while a target stays down.
#
# Designed to run as a HomeDroid deployment on an old Android phone
# (Alpine userland), but it is plain POSIX sh and runs anywhere:
# any Linux box, a Raspberry Pi, or the included Docker image.
#
# Configuration: sentinel.conf next to this script (or $SENTINEL_CONFIG),
# overridable by environment variables. See sentinel.conf.example.
#
# Usage:
#   sh sentinel.sh              run forever (the normal mode)
#   sh sentinel.sh --once       run one check cycle and exit
#   sh sentinel.sh --test-notify  send a test ntfy notification and exit
#   sh sentinel.sh --check-config validate config, print it, and exit

# ---------------------------------------------------------------- defaults
NTFY_SERVER="${NTFY_SERVER:-https://ntfy.sh}"
NTFY_TOPIC="${NTFY_TOPIC:-}"
NTFY_TOKEN="${NTFY_TOKEN:-}"
INTERVAL="${INTERVAL:-120}"
FAIL_THRESHOLD="${FAIL_THRESHOLD:-2}"
SENTINEL_NAME="${SENTINEL_NAME:-Sentinel}"
TARGETS="${TARGETS:-}"

BASE="${SENTINEL_HOME:-$(pwd)}"
STATE_DIR="$BASE/state"
LOG_FILE="${SENTINEL_LOG:-$BASE/sentinel.log}"

die() { echo "sentinel: error: $*" >&2; exit 2; }

# ------------------------------------------------------------------- config
# Config file format (one setting per line, # comments, blank lines ok):
#   NTFY_SERVER=https://ntfy.sh
#   NTFY_TOPIC=my-unguessable-topic
#   NTFY_TOKEN=            (optional, for protected/self-hosted ntfy)
#   INTERVAL=120
#   FAIL_THRESHOLD=2
#   SENTINEL_NAME=Sentinel
#   TARGET=router|ping|192.168.1.1
#   TARGET=dashboard|http|http://192.168.1.10:8080/
#   TARGET=api|http|http://192.168.1.10:9000/health|200   (expected code)
# Environment variables override the file; TARGETS env var (newline-
# separated name|type|address lines) overrides TARGET= lines.

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CONFIG_FILE="${SENTINEL_CONFIG:-$SCRIPT_DIR/sentinel.conf}"
[ -f "$CONFIG_FILE" ] || CONFIG_FILE="./sentinel.conf"

load_config() {
  [ -f "$CONFIG_FILE" ] || return 0
  file_targets=""
  while IFS= read -r line || [ -n "$line" ]; do
    # trim leading whitespace
    line=$(printf '%s' "$line" | sed 's/^[[:space:]]*//')
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%=*}
    value=${line#*=}
    [ "$key" != "$line" ] || die "bad config line (no '='): $line"
    # strip surrounding quotes from value
    case "$value" in
      \"*\") value=${value#\"}; value=${value%\"} ;;
      \'*\') value=${value#\'}; value=${value%\'} ;;
    esac
    case "$key" in
      TARGET) file_targets="$file_targets$value
" ;;
      NTFY_SERVER)   [ -n "${NTFY_SERVER_SET:-}" ]   || NTFY_SERVER="$value" ;;
      NTFY_TOPIC)    [ -n "${NTFY_TOPIC_SET:-}" ]    || NTFY_TOPIC="$value" ;;
      NTFY_TOKEN)    [ -n "${NTFY_TOKEN_SET:-}" ]    || NTFY_TOKEN="$value" ;;
      INTERVAL)      [ -n "${INTERVAL_SET:-}" ]      || INTERVAL="$value" ;;
      FAIL_THRESHOLD) [ -n "${FAIL_THRESHOLD_SET:-}" ] || FAIL_THRESHOLD="$value" ;;
      SENTINEL_NAME) [ -n "${SENTINEL_NAME_SET:-}" ] || SENTINEL_NAME="$value" ;;
      *) die "unknown config key '$key' in $CONFIG_FILE" ;;
    esac
  done < "$CONFIG_FILE"
  if [ -z "$TARGETS" ]; then
    TARGETS="$file_targets"
  fi
}

# Remember which settings came from the environment so they win over file.
[ -n "${NTFY_SERVER:-}" ] && [ "$NTFY_SERVER" != "https://ntfy.sh" ] && NTFY_SERVER_SET=1
[ -n "$NTFY_TOPIC" ] && NTFY_TOPIC_SET=1
[ -n "$NTFY_TOKEN" ] && NTFY_TOKEN_SET=1
[ "$INTERVAL" != "120" ] && INTERVAL_SET=1
[ "$FAIL_THRESHOLD" != "2" ] && FAIL_THRESHOLD_SET=1
[ "$SENTINEL_NAME" != "Sentinel" ] && SENTINEL_NAME_SET=1

is_positive_int() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -gt 0 ]
}

validate_config() {
  command -v curl >/dev/null 2>&1 || die "curl not found — install it (Alpine: apk add --no-cache curl)"
  command -v ping >/dev/null 2>&1 || die "ping not found — install iputils (Alpine: apk add --no-cache iputils)"
  [ -n "$NTFY_TOPIC" ] || die "NTFY_TOPIC is not set — copy sentinel.conf.example to sentinel.conf and pick an unguessable topic"
  case "$NTFY_TOPIC" in
    *[!A-Za-z0-9_-]*) die "NTFY_TOPIC '$NTFY_TOPIC' contains invalid characters (use letters, digits, - and _)" ;;
    change-me*) die "NTFY_TOPIC is still the example placeholder — pick your own unguessable topic" ;;
  esac
  case "$NTFY_SERVER" in
    http://*|https://*) ;;
    *) die "NTFY_SERVER must start with http:// or https:// (got '$NTFY_SERVER')" ;;
  esac
  NTFY_SERVER=${NTFY_SERVER%/}
  is_positive_int "$INTERVAL" || die "INTERVAL must be a positive integer number of seconds (got '$INTERVAL')"
  is_positive_int "$FAIL_THRESHOLD" || die "FAIL_THRESHOLD must be a positive integer (got '$FAIL_THRESHOLD')"
  [ -n "$(printf '%s' "$TARGETS" | tr -d '[:space:]')" ] || die "no targets configured — add TARGET=name|ping|address lines to $CONFIG_FILE"
  echo "$TARGETS" | while IFS='|' read -r name type addr _rest; do
    [ -n "$name" ] || continue
    case "$name" in
      *[!A-Za-z0-9_-]*) echo "sentinel: error: target name '$name' invalid (letters, digits, - and _ only)" >&2; exit 2 ;;
    esac
    case "$type" in
      ping|http) ;;
      *) echo "sentinel: error: target '$name' has unknown type '$type' (ping or http)" >&2; exit 2 ;;
    esac
    [ -n "$addr" ] || { echo "sentinel: error: target '$name' has no address" >&2; exit 2; }
    if [ "$type" = "http" ]; then
      case "$addr" in
        http://*|https://*) ;;
        *) echo "sentinel: error: http target '$name' address must be a URL (got '$addr')" >&2; exit 2 ;;
      esac
    fi
  done || exit 2
}

# -------------------------------------------------------------------- logic
log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG_FILE"
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*"
}

notify() {
  # $1 title, $2 message, $3 priority, $4 tags
  if [ -n "$NTFY_TOKEN" ]; then
    curl -s -m 15 -o /dev/null \
      -H "Title: $1" -H "Priority: $3" -H "Tags: $4" \
      -H "Authorization: Bearer $NTFY_TOKEN" \
      -d "$2" "$NTFY_SERVER/$NTFY_TOPIC"
  else
    curl -s -m 15 -o /dev/null \
      -H "Title: $1" -H "Priority: $3" -H "Tags: $4" \
      -d "$2" "$NTFY_SERVER/$NTFY_TOPIC"
  fi
  log "notify: $1 — $2"
}

check_one() {
  # $1 type, $2 address, $3 expected HTTP code (optional); 0 = up
  if [ "$1" = "ping" ]; then
    ping -c 2 -W 2 "$2" >/dev/null 2>&1
  else
    code=$(curl -s -m 8 -o /dev/null -w '%{http_code}' "$2")
    [ "$code" = "${3:-200}" ]
  fi
}

run_cycle() {
  echo "$TARGETS" | while IFS='|' read -r name type addr expect; do
    [ -n "$name" ] || continue
    state_file="$STATE_DIR/$name.state"
    fails_file="$STATE_DIR/$name.fails"
    state=$(cat "$state_file" 2>/dev/null || echo up)
    fails=$(cat "$fails_file" 2>/dev/null || echo 0)
    case "$fails" in ''|*[!0-9]*) fails=0 ;; esac
    if check_one "$type" "$addr" "$expect"; then
      echo 0 > "$fails_file"
      if [ "$state" = "down" ]; then
        echo up > "$state_file"
        notify "$SENTINEL_NAME: $name is back" "$name ($addr) recovered." default white_check_mark
      fi
      log "$name up"
    else
      fails=$((fails + 1))
      echo "$fails" > "$fails_file"
      log "$name FAIL ($fails consecutive)"
      if [ "$state" = "up" ] && [ "$fails" -ge "$FAIL_THRESHOLD" ]; then
        echo down > "$state_file"
        notify "$SENTINEL_NAME: $name is DOWN" "$name ($addr) failed $fails checks in a row." high rotating_light
      fi
    fi
  done
}

target_names() {
  echo "$TARGETS" | while IFS='|' read -r name _type _addr _rest; do
    [ -n "$name" ] && printf '%s ' "$name"
  done
}

# --------------------------------------------------------------------- main
load_config
validate_config
mkdir -p "$STATE_DIR" || die "cannot create state directory $STATE_DIR"

case "${1:-}" in
  --once|once)
    run_cycle
    ;;
  --test-notify)
    notify "$SENTINEL_NAME test" "Test notification from $SENTINEL_NAME. Watching: $(target_names)" default satellite
    echo "Test notification sent to $NTFY_SERVER/$NTFY_TOPIC"
    ;;
  --check-config)
    echo "Config OK ($CONFIG_FILE)"
    echo "  NTFY_SERVER=$NTFY_SERVER"
    echo "  NTFY_TOPIC=$NTFY_TOPIC"
    echo "  NTFY_TOKEN=$([ -n "$NTFY_TOKEN" ] && echo '(set)' || echo '(not set)')"
    echo "  INTERVAL=$INTERVAL FAIL_THRESHOLD=$FAIL_THRESHOLD"
    echo "  Targets:"
    echo "$TARGETS" | while IFS='|' read -r name type addr expect; do
      [ -n "$name" ] && echo "    $name ($type) $addr ${expect:+expect $expect}"
    done
    ;;
  ''|--run)
    log "sentinel starting (interval ${INTERVAL}s, threshold $FAIL_THRESHOLD)"
    notify "$SENTINEL_NAME online" "$SENTINEL_NAME started. Watching: $(target_names)" low satellite
    while true; do
      run_cycle
      sleep "$INTERVAL"
    done
    ;;
  -h|--help)
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *)
    die "unknown argument '$1' (try --help)"
    ;;
esac

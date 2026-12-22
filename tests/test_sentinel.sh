#!/bin/sh
# Sentinel logic tests: fake ntfy endpoint captures notifications.
# Run from repo root: sh tests/test_sentinel.sh
set -u
cd "$(dirname "$0")/.." || exit 1
TMP=$(mktemp -d)
trap 'kill $NTFY_PID $HTTP_PID 2>/dev/null; rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }

# --- fake ntfy: appends "Title|body" lines to $TMP/ntfy.log
cat > "$TMP/fake_ntfy.py" <<'PY'
import http.server, sys
log = sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', 0))).decode()
        with open(log, 'a') as f:
            f.write("%s|%s|%s\n" % (self.path, self.headers.get('Title',''), body))
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
PY
python3 "$TMP/fake_ntfy.py" 18099 "$TMP/ntfy.log" & NTFY_PID=$!
sleep 1

export SENTINEL_HOME="$TMP/home"
export NTFY_SERVER="http://127.0.0.1:18099"
export NTFY_TOPIC="test-topic-123"
export FAIL_THRESHOLD=2
# web target points at a port with nothing listening (yet)
export TARGETS="local|ping|127.0.0.1
web|http|http://127.0.0.1:18098/"
export SENTINEL_CONFIG="$TMP/nonexistent.conf"

count() { grep -c "$1" "$TMP/ntfy.log" 2>/dev/null || echo 0; }

# cycle 1: first failure, below threshold -> no alert
sh sentinel.sh --once >/dev/null 2>&1
[ "$(count 'DOWN')" = "0" ] && ok "no alert below threshold" || bad "no alert below threshold"

# cycle 2: second consecutive failure -> DOWN alert
sh sentinel.sh --once >/dev/null 2>&1
[ "$(count 'web is DOWN')" = "1" ] && ok "DOWN alert at threshold" || bad "DOWN alert at threshold"

# cycle 3: still down -> no repeat
sh sentinel.sh --once >/dev/null 2>&1
[ "$(count 'web is DOWN')" = "1" ] && ok "no repeat alert while down" || bad "no repeat alert while down"

# bring web up -> recovery alert on first success
python3 -m http.server 18098 --bind 127.0.0.1 >/dev/null 2>&1 & HTTP_PID=$!
sleep 1
sh sentinel.sh --once >/dev/null 2>&1
[ "$(count 'web is back')" = "1" ] && ok "recovery alert" || bad "recovery alert"

# healthy cycle -> nothing new
before=$(wc -l < "$TMP/ntfy.log")
sh sentinel.sh --once >/dev/null 2>&1
after=$(wc -l < "$TMP/ntfy.log")
[ "$before" = "$after" ] && ok "silent when all up" || bad "silent when all up"

# --test-notify
sh sentinel.sh --test-notify >/dev/null 2>&1
[ "$(count 'test')" -ge 1 ] && ok "--test-notify sends" || bad "--test-notify sends"

# --- config validation
expect_fail() {
  desc=$1; shift
  if env "$@" sh sentinel.sh --check-config >/dev/null 2>&1; then
    bad "validation: $desc"
  else
    ok "validation: $desc"
  fi
}
expect_fail "missing topic"        NTFY_TOPIC=
expect_fail "placeholder topic"    NTFY_TOPIC=change-me-please
expect_fail "bad topic chars"      NTFY_TOPIC="has space"
expect_fail "bad interval"         INTERVAL=abc
expect_fail "zero threshold"       FAIL_THRESHOLD=0
expect_fail "no targets"           TARGETS=
expect_fail "bad target type"      TARGETS="x|tcp|127.0.0.1"
expect_fail "http target not URL"  TARGETS="x|http|127.0.0.1"
expect_fail "bad target name"      TARGETS="bad name|ping|127.0.0.1"

# valid config passes
if sh sentinel.sh --check-config >/dev/null 2>&1; then
  ok "validation: good config passes"
else
  bad "validation: good config passes"
fi

# config file parsing (TARGET= lines, comments, quotes)
cat > "$TMP/good.conf" <<'EOF'
# comment
NTFY_TOPIC="file-topic-456"
INTERVAL=60
TARGET=router|ping|192.168.1.1
TARGET=dash|http|http://192.168.1.10:8080/|200
EOF
out=$(SENTINEL_CONFIG="$TMP/good.conf" NTFY_TOPIC= TARGETS= sh sentinel.sh --check-config 2>&1)
case "$out" in
  *"file-topic-456"*"router (ping)"*"dash (http)"*) ok "config file parsing" ;;
  *) bad "config file parsing"; echo "$out" ;;
esac

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]

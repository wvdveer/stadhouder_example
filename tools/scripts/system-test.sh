#!/usr/bin/env bash
# Curl-driven smoke test against the real chat app served by the local dev
# server. Prerequisites:
#   - tools/scripts/build-tools.sh, app built, tools/scripts/copy-to-site.sh
#   - tools/scripts/start-site.sh running (default http://127.0.0.1:8080;
#     override with the BASE_URL env var)
# Exercises the chat room's actual wire protocol - see the doc comment at
# the top of app/src/main.rs - proving the whole stack (client CGI binary,
# named-pipe transport, cron-sim-started app, engine logic) genuinely
# works end to end. Modeled on the parent stadhouder repo's own
# system-test.sh, scaled down to this one small app.
set -o pipefail

BASE_URL="${BASE_URL:-http://127.0.0.1:8080}"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "ok       $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL     $1" >&2; }

assert_contains() {
    case "$2" in
        *"$3"*) pass "$1" ;;
        *) fail "$1 - expected to find '$3' in: $2" ;;
    esac
}

echo "=== stadhouder-example system test against $BASE_URL ==="

send_request() {
    curl -fsS --data "$1" "$BASE_URL/cgi-bin/stadhouder/client"
}

connect_user() {
    curl -fsS --data '{"kind":"connect","user_id":"'"$1"'"}' "$BASE_URL/cgi-bin/stadhouder/client"
}

send_to() {
    send_request '{"kind":"send","connection_id":"'"$1"'","message":'"$2"'}'
}

poll_conn() {
    send_request '{"kind":"poll","connection_id":"'"$1"'","wait_ms":'"${2:-0}"'}'
}

connection_id_of() {
    echo "$1" | sed -nE 's/.*"connection_id":"([^"]+)".*/\1/p'
}

# poll_until <description> <connection id> <needle> - polls (blocking,
# 2s at a time) until a batch contains the needle, up to ~16s total - the
# service's own connection-scan cadence can take a few seconds. Polls
# drain the outbox, so per-connection expectations must be asserted in
# arrival order, and a message already matched can't be checked again -
# use poll_until_capture for messages carrying more than one fact to
# assert.
poll_until() {
    local tries=0 reply=""
    while [ $tries -lt 8 ]; do
        reply="$(poll_conn "$2" 2000)"
        case "$reply" in *"$3"*) pass "$1"; return ;; esac
        tries=$((tries + 1))
    done
    fail "$1 - '$3' never arrived; last reply: $reply"
}

# poll_until_capture <connection id> <needle> - like poll_until but
# doesn't pass/fail itself; returns 0/1 and leaves the matching (or last)
# batch in $POLL_CAPTURED, so multiple substrings can be checked against
# the SAME batch without re-polling (a poll drains the outbox - the
# message would be gone on a second call).
POLL_CAPTURED=""
poll_until_capture() {
    local tries=0 reply=""
    while [ $tries -lt 8 ]; do
        reply="$(poll_conn "$1" 2000)"
        case "$reply" in *"$2"*) POLL_CAPTURED="$reply"; return 0 ;; esac
        tries=$((tries + 1))
    done
    POLL_CAPTURED="$reply"
    return 1
}

body="$(send_request '{"kind":"status"}')" \
    || fail "status: client program reachable (is start-site.sh running, and copy-to-site.sh staged the binaries?)"
assert_contains "status: envelope ok" "$body" '"ok":true'

# Alice connects first and stays through the rest of this script, as a
# witness to bob's join/chat/typing/leave.
reply="$(connect_user alice)"
ALICE="$(connection_id_of "$reply")"
if [ -n "$ALICE" ]; then
    pass "connect: alice mints a connection id"
else
    fail "connect: no connection id in reply: $reply"
fi
poll_conn "$ALICE" 0 >/dev/null  # drain alice's own "joined" broadcast

reply="$(connect_user bob)"
BOB="$(connection_id_of "$reply")"
if [ -n "$BOB" ]; then
    pass "connect: bob mints a connection id"
else
    fail "connect: no connection id in reply: $reply"
fi
poll_until "roster: alice is told bob joined" "$ALICE" "\"type\":\"joined\",\"user\":\"bob\""

send_to "$BOB" '{"cmd":"who"}' >/dev/null
if poll_until_capture "$BOB" '"type":"roster"'; then
    pass "who: bob receives a roster reply"
    assert_contains "who: roster lists alice" "$POLL_CAPTURED" '"alice"'
    assert_contains "who: roster lists bob"   "$POLL_CAPTURED" '"bob"'
else
    fail "who: bob never received a roster reply; last: $POLL_CAPTURED"
fi

send_to "$BOB" '{"cmd":"chat","text":"hello room"}' >/dev/null
if poll_until_capture "$ALICE" '"type":"chat"'; then
    pass "chat: alice receives bob's message"
    assert_contains "chat: message is from bob"     "$POLL_CAPTURED" '"user":"bob"'
    assert_contains "chat: message text is correct" "$POLL_CAPTURED" '"text":"hello room"'
else
    fail "chat: alice never received bob's message; last: $POLL_CAPTURED"
fi

send_to "$BOB" '{"cmd":"chat","text":"   "}' >/dev/null
sleep 0.3
alice_reply="$(poll_conn "$ALICE" 0)"
case "$alice_reply" in
    *'"type":"chat"'*) fail "chat: whitespace-only text was broadcast anyway: $alice_reply" ;;
    *) pass "chat: whitespace-only text is dropped, not broadcast" ;;
esac

send_to "$BOB" '{"cmd":"bogus"}' >/dev/null
poll_until "error: unrecognised command reported to sender" "$BOB" "unknown command 'bogus'"

send_to "$BOB" '{"cmd":"typing"}' >/dev/null
poll_until "typing: alice is notified bob is typing" "$ALICE" "\"type\":\"typing\",\"user\":\"bob\""

assert_contains "close: bob disconnects cleanly" "$(send_request '{"kind":"close","connection_id":"'"$BOB"'"}')" '"closed":true'
if poll_until_capture "$ALICE" "\"type\":\"left\",\"user\":\"bob\""; then
    pass "leave: alice is notified bob left"
    assert_contains "leave: close reason is client_disconnected" "$POLL_CAPTURED" '"reason":"client_disconnected"'
else
    fail "leave: alice was never notified of bob's close; last: $POLL_CAPTURED"
fi

echo "=== $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

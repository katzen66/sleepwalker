#!/bin/sh
# sleepwalker - check a URL condition via curl; spin a host up/down.
# POSIX sh.
set -eu

CONFIG_FILE="${CONFIG_FILE:-/etc/sleepwalker.conf}"
if [ -f "$CONFIG_FILE" ]; then
    # shellcheck source=/dev/null
    . "$CONFIG_FILE"
fi

# Derive a stable per-config ID from the config file path (POSIX cksum).
# Override with CONFIG_ID if you want a fixed/custom state namespace.
if [ -z "${CONFIG_ID:-}" ]; then
    CONFIG_ID=$(printf '%s' "$CONFIG_FILE" | cksum | awk '{print $1}')
fi

CHECK_URL="${CHECK_URL:-}"
EXPECTED_CODE="${EXPECTED_CODE:-200}"          # normal "true" response code
STICKY_CODE="${STICKY_CODE:-}"                  # special code that flips sticky mode (empty = disabled)
SPIN_UP_CMD="${SPIN_UP_CMD:-}"
SPIN_DOWN_CMD="${SPIN_DOWN_CMD:-}"
HOST_UP_CHECK_CMD="${HOST_UP_CHECK_CMD:-}"     # optional: exit 0 => host is up
CHECK_INTERVAL="${CHECK_INTERVAL:-60}"           # seconds, loop mode only
MODE="${MODE:-loop}"                             # loop | once
STATE_DIR="${STATE_DIR:-/tmp/sleepwalker/$CONFIG_ID}"
STICKY_FILE="${STICKY_FILE:-$STATE_DIR/keepup}"
CURL_TIMEOUT="${CURL_TIMEOUT:-10}"

log() {
    printf '%s [sleepwalker] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

die() {
    log "ERROR: $*"
    exit 1
}

ensure_state_dir() {
    [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR"
}

sticky_is_on() {
    [ -f "$STICKY_FILE" ]
}

sticky_set() {
    ensure_state_dir
    case "${1:-status}" in
        on)
            touch "$STICKY_FILE"
            log "sticky keep-up: ON ($STICKY_FILE)"
            ;;
        off)
            rm -f "$STICKY_FILE"
            log "sticky keep-up: OFF"
            ;;
        toggle)
            if sticky_is_on; then
                rm -f "$STICKY_FILE"
                log "sticky keep-up: OFF"
            else
                touch "$STICKY_FILE"
                log "sticky keep-up: ON ($STICKY_FILE)"
            fi
            ;;
        status)
            if sticky_is_on; then
                printf 'sticky: on\n'
            else
                printf 'sticky: off\n'
            fi
            ;;
        *)
            die "usage: $0 sticky on|off|toggle|status"
            ;;
    esac
}

host_is_up() {
    if [ -n "$HOST_UP_CHECK_CMD" ]; then
        sh -c "$HOST_UP_CHECK_CMD" >/dev/null 2>&1
        return $?
    fi
    # No probe configured: fall back to local state.
    [ -f "$STATE_DIR/host.up" ]
}

mark_up()   { ensure_state_dir; : > "$STATE_DIR/host.up"; }
mark_down() { rm -f "$STATE_DIR/host.up"; }

spin_up() {
    if host_is_up; then
        log "host already up; no spin-up"
        mark_up
        return 0
    fi
    [ -n "$SPIN_UP_CMD" ] || die "SPIN_UP_CMD is not set"
    log "spinning up: $SPIN_UP_CMD"
    if sh -c "$SPIN_UP_CMD"; then
        mark_up
        log "spin-up complete"
        return 0
    fi
    rc=$?
    log "spin-up failed (exit $rc)"
    return $rc
}

spin_down() {
    if ! host_is_up; then
        log "host already down; no spin-down"
        mark_down
        return 0
    fi
    [ -n "$SPIN_DOWN_CMD" ] || die "SPIN_DOWN_CMD is not set"
    log "spinning down: $SPIN_DOWN_CMD"
    if sh -c "$SPIN_DOWN_CMD"; then
        mark_down
        log "spin-down complete"
        return 0
    fi
    rc=$?
    log "spin-down failed (exit $rc)"
    return $rc
}

get_code() {
    [ -n "$CHECK_URL" ] || die "CHECK_URL is not set"
    # Curl errors/timeouts yield empty code => treated as false.
    code=$(curl --silent --show-error --max-time "$CURL_TIMEOUT" \
        --output /dev/null --write-out '%{http_code}' \
        "$CHECK_URL" 2>/dev/null) || code=""
    printf '%s' "$code"
}

last_code_get() {
    if [ -f "$STATE_DIR/last_code" ]; then
        cat "$STATE_DIR/last_code"
    else
        printf ''
    fi
}

last_code_set() {
    ensure_state_dir
    printf '%s' "$1" > "$STATE_DIR/last_code"
}

check_once() {
    code=$(get_code)
    last=$(last_code_get)

    sticky_state="off"
    if sticky_is_on; then sticky_state="on"; fi
    log "check url=$CHECK_URL code=${code:-none} expected=$EXPECTED_CODE sticky_code=${STICKY_CODE:-none} sticky=$sticky_state"

    # Flip sticky on transition into STICKY_CODE (edge-triggered, avoids flapping).
    if [ -n "$STICKY_CODE" ] && [ "$code" = "$STICKY_CODE" ] && [ "$last" != "$STICKY_CODE" ]; then
        if sticky_is_on; then
            rm -f "$STICKY_FILE"
            log "sticky keep-up toggled OFF by special code ($code)"
        else
            ensure_state_dir
            touch "$STICKY_FILE"
            log "sticky keep-up toggled ON by special code ($code)"
        fi
    fi
    last_code_set "$code"

    if sticky_is_on; then
        log "sticky is ON; keeping host up"
        spin_up || return $?
        return 0
    fi

    if [ "$code" = "$EXPECTED_CODE" ]; then
        spin_up || return $?
    else
        # First false check => spin down immediately.
        spin_down || return $?
    fi
}

run_loop() {
    log "starting loop (interval=${CHECK_INTERVAL}s url=$CHECK_URL expected=$EXPECTED_CODE sticky_code=${STICKY_CODE:-none})"
    while :; do
        check_once || log "check cycle failed (continuing)"
        sleep "$CHECK_INTERVAL"
    done
}

usage() {
    cat <<'EOF'
Usage:
  sleepwalker.sh run                  Run checks (MODE=loop|once, default loop)
  sleepwalker.sh once                 Single check then exit (for cron/systemd timer)
  sleepwalker.sh loop                 Continuous checks with sleep interval
  sleepwalker.sh sticky on|off|toggle|status
                                      Manual sticky keep-up toggle

Config (env vars or CONFIG_FILE, default /etc/sleepwalker.conf):
  CHECK_URL          URL to probe (required)
  EXPECTED_CODE      HTTP code meaning "true" (default: 200)
  STICKY_CODE        HTTP code that flips sticky keep-up on/off (optional)
  SPIN_UP_CMD        Command to spin host up (required)
  SPIN_DOWN_CMD      Command to spin host down (required)
  HOST_UP_CHECK_CMD  Optional: exit 0 if host is already up
  CHECK_INTERVAL     Seconds between checks in loop mode (default: 60)
  CURL_TIMEOUT       Curl max-time seconds (default: 10)
  MODE               loop | once (default: loop)
  CONFIG_ID          State namespace ID (default: cksum hash of CONFIG_FILE path)
  STATE_DIR          State dir (default: /var/lib/sleepwalker/$CONFIG_ID)
  STICKY_FILE        Sticky toggle file (default: $STATE_DIR/keepup)
  CONFIG_FILE        Config file to source (default: /etc/sleepwalker.conf)
EOF
}

main() {
    cmd="${1:-run}"
    case "$cmd" in
        sticky)  sticky_set "${2:-status}" ;;
        once)    ensure_state_dir; check_once ;;
        loop)    ensure_state_dir; run_loop ;;
        run)
            ensure_state_dir
            case "$MODE" in
                once) check_once ;;
                loop) run_loop ;;
                *)    die "invalid MODE=$MODE (expected loop|once)" ;;
            esac
            ;;
        -h|--help|help) usage ;;
        *) usage >&2; exit 2 ;;
    esac
}

main "$@"

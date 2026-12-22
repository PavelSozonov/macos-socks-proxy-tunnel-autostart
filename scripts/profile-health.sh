#!/bin/bash
# Included in the applied profile. Each watchdog supervises one launchd job.
# shellcheck disable=SC2154

probe() {
    local url="$1"
    local -a proxy extra=()
    if [[ $kind == tunnel ]]; then
        proxy=(--socks5-hostname "127.0.0.1:$SOCKS_PORT")
    else
        proxy=(--proxy "http://127.0.0.1:$LISTEN_PORT")
    fi
    if [[ ${2:-} == --timed ]]; then
        extra=(-w '%{time_total}')
    fi
    LC_ALL=C curl -q --max-time "$WATCHDOG_TIMEOUT" --noproxy "" "${proxy[@]}" \
        --fail --silent --output /dev/null ${extra[@]+"${extra[@]}"} -- "$url"
}

check_profile() {
    local profile_name="${name:-}" proto="HTTP" width="${CHECK_NAME_WIDTH:-10}"
    local endpoint="(127.0.0.1:$LISTEN_PORT)" raw_time="" latency_suffix="" ms
    if [[ -z $profile_name ]]; then
        profile_name=$(basename "$instance")
    fi
    [[ $kind == tunnel ]] && proto="SOCKS5"
    if ! [[ $width =~ ^[1-9][0-9]*$ ]]; then
        width=10
    elif (( ${#width} > 2 || width > 64 )); then
        width=64
    fi
    if ! owns_port "$(job_pid "$label")" "$LISTEN_PORT"; then
        printf '✗ %-*s  %-6s %-17s FAIL (listener unavailable)\n' "$width" "$profile_name" "$proto" "$endpoint" >&2
        return 1
    fi
    if raw_time=$(probe "$WATCHDOG_URL" --timed) || raw_time=$(probe "$WATCHDOG_FALLBACK_URL" --timed); then
        if [[ $raw_time =~ ^[0-9]+([.][0-9]+)?$ ]]; then
            ms=$(LC_ALL=C awk -v t="$raw_time" 'BEGIN { printf "%.0f", int((t * 1000) + 0.5) }')
            latency_suffix="  (${ms} ms)"
        fi
        printf '✓ %-*s  %-6s %-17s OK%s\n' "$width" "$profile_name" "$proto" "$endpoint" "$latency_suffix"
    else
        printf '✗ %-*s  %-6s %-17s FAIL (both end-to-end checks failed)\n' "$width" "$profile_name" "$proto" "$endpoint" >&2
        return 1
    fi
}

health_log() { printf '%s %s: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$label" "$*"; }

watchdog_step() {
    local now pid
    now=$(date +%s)
    pid=$(job_pid "$label")
    if ! owns_port "$pid" "$SOCKS_PORT"; then
        if [[ $state != listener ]]; then
            health_log "SOCKS listener unavailable; waiting for launchd"
            state=listener
        fi
        if (( first_failure == 0 )); then first_failure=$now; fi
        failures=0
        return 0
    fi

    if [[ -n $last_pid && $pid != "$last_pid" ]]; then
        failures=0
        grace_until=$((now + 10))
    fi
    last_pid=$pid

    if probe "$WATCHDOG_URL"; then
        healthy
        return 0
    fi
    if (( first_failure == 0 )); then first_failure=$now; fi
    if [[ $state != traffic ]]; then health_log "primary SOCKS health check failed"; fi
    state=traffic
    failures=$((failures + 1))
    if (( failures < WATCHDOG_FAILURES || now < cooldown_until || now < grace_until )); then
        return 0
    fi

    if probe "$WATCHDOG_FALLBACK_URL"; then
        health_log "secondary health check passed; kept the SSH connection"
        healthy
        return 0
    fi

    # A user operation may have replaced this process while curl was waiting.
    # Hold the same lock as the installer while checking again and restarting.
    local result=0
    with_profile_lock "$operation_lock" "$instance/applied.sh" watchdog-restart "$pid" "$SOCKS_PORT" \
        >/dev/null 2>&1 || result=$?
    case $result in
        0) health_log "both SOCKS checks failed; requested SSH restart" ;;
        3) health_log "both SOCKS checks failed; launchd rejected restart" ;;
        *) return 0 ;;
    esac
    cooldown_until=$(($(date +%s) + backoff))
    if (( backoff < 300 )); then
        backoff=$((backoff * 2))
        if (( backoff > 300 )); then backoff=300; fi
    fi
    failures=0
}

watchdog_restart() {
    local expected_pid="$1" port="$2" current_pid
    current_pid=$(job_pid "$label")
    [[ $current_pid == "$expected_pid" ]] && owns_port "$current_pid" "$port" || return 2
    launchctl kickstart -k "$domain/$label" || return 3
}

healthy() {
    if (( first_failure > 0 )); then
        health_log "SOCKS health restored after $(($(date +%s) - first_failure))s"
    fi
    state=healthy
    first_failure=0
    failures=0
    cooldown_until=0
    grace_until=0
    backoff=30
}

run_watchdog() {
    local cycles="${1:-0}" iteration=0 interval
    local failures=0 first_failure=0 cooldown_until=0 grace_until=0 backoff=30
    local last_pid="" state=initial operation_lock="${instance%/*/*}/.lock"
    while (( cycles == 0 || iteration < cycles )); do
        watchdog_step
        iteration=$((iteration + 1))
        if (( cycles > 0 && iteration >= cycles )); then break; fi
        interval=$WATCHDOG_INTERVAL
        # The battery interval applies while healthy or waiting for launchd.
        # Once a SOCKS failure is observed, confirm it without another minute
        # of idle waiting.
        if [[ $state != traffic ]] && pmset -g batt 2>/dev/null | grep -q 'Battery Power'; then
            interval=$WATCHDOG_INTERVAL_BATTERY
        fi
        sleep "$interval"
    done
}

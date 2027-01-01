#!/bin/bash
# Sourced by profile.sh; selected settings are passed to the applied runtime.
# shellcheck disable=SC2034,SC2154

fail() { printf '%s\n' "$*" >&2; exit 1; }

valid_port() {
    [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

xml() { printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

loaded() { launchctl print "$domain/$1" >/dev/null 2>&1; }

read_config() {
    local line key value
    [[ -f $1 && -r $1 ]] || fail "Could not read the profile configuration."
    SSH_USER='' SSH_SERVER='' SSH_KEY_FILE="$HOME/.ssh/id_ed25519"
    SSH_JUMP='' SSH_JUMP_HOST_KEY_SHA256='' JUMP_KEY_LINE='' GOST_BIN=''
    LABEL_PREFIX=macos-tunnel
    SOCKS_PORT=8090 GOST_HTTP_PORT=8118 GOST_LOG_LEVEL=warn
    WATCHDOG_INTERVAL=3 WATCHDOG_INTERVAL_BATTERY=60 WATCHDOG_FAILURES=3 WATCHDOG_TIMEOUT=6
    WATCHDOG_BACKOFF_INITIAL=30 WATCHDOG_BACKOFF_MAX=300 WATCHDOG_BACKOFF_RESET=300
    WATCHDOG_RESTART_LIMIT=4 WATCHDOG_RESTART_WINDOW=900
    WATCHDOG_URL=http://www.google.com/generate_204
    WATCHDOG_FALLBACK_URL=https://www.cloudflare.com/cdn-cgi/trace
    LOG_CAP_BYTES=104857600 LOG_CAP_INTERVAL=300 LOG_CAP_KEEP_LINES=2000
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
        [[ $line == *=* ]] || fail "Use literal KEY=value lines in the profile."
        key=${line%%=*}
        value=${line#*=}
        case $key in
            LABEL_PREFIX|SSH_USER|SSH_SERVER|SSH_KEY_FILE|SSH_JUMP|SSH_JUMP_HOST_KEY_SHA256|SOCKS_PORT|GOST_HTTP_PORT|GOST_LOG_LEVEL|WATCHDOG_INTERVAL|WATCHDOG_INTERVAL_BATTERY|WATCHDOG_FAILURES|WATCHDOG_TIMEOUT|WATCHDOG_BACKOFF_INITIAL|WATCHDOG_BACKOFF_MAX|WATCHDOG_BACKOFF_RESET|WATCHDOG_RESTART_LIMIT|WATCHDOG_RESTART_WINDOW|WATCHDOG_URL|WATCHDOG_FALLBACK_URL|LOG_CAP_BYTES|LOG_CAP_INTERVAL|LOG_CAP_KEEP_LINES)
                printf -v "$key" '%s' "$value" ;;
            *) fail "Unknown setting in the profile." ;;
        esac
    done < "$1"
    [[ $LABEL_PREFIX =~ ^[a-z0-9][a-z0-9.-]*[a-z0-9]$ && $LABEL_PREFIX != *..* ]] ||
        fail "Set LABEL_PREFIX to lowercase letters, digits, dots and hyphens."
    valid_port "$SOCKS_PORT" || fail "Set SOCKS_PORT to a port from 1 to 65535."
    local item
    for item in "$WATCHDOG_INTERVAL" "$WATCHDOG_INTERVAL_BATTERY" "$WATCHDOG_FAILURES" "$WATCHDOG_TIMEOUT" "$WATCHDOG_BACKOFF_INITIAL" "$WATCHDOG_BACKOFF_MAX" "$WATCHDOG_RESTART_WINDOW" "$LOG_CAP_INTERVAL"; do
        [[ $item =~ ^[1-9][0-9]{0,5}$ ]] || fail "Invalid watchdog or log cap interval."
    done
    for item in "$WATCHDOG_BACKOFF_RESET" "$WATCHDOG_RESTART_LIMIT"; do
        [[ $item =~ ^(0|[1-9][0-9]{0,5})$ ]] || fail "Invalid watchdog backoff or restart limit."
    done
    (( WATCHDOG_BACKOFF_MAX >= WATCHDOG_BACKOFF_INITIAL )) ||
        fail "Set WATCHDOG_BACKOFF_MAX greater than or equal to WATCHDOG_BACKOFF_INITIAL."
    [[ $LOG_CAP_BYTES =~ ^[1-9][0-9]{0,11}$ && $LOG_CAP_KEEP_LINES =~ ^[0-9]{1,6}$ ]] ||
        fail "Invalid log cap limits."
    local url
    for url in "$WATCHDOG_URL" "$WATCHDOG_FALLBACK_URL"; do
        [[ $url =~ ^https?://[^[:space:]@]+$ ]] || fail "Set health check URLs to HTTP(S) without credentials."
    done
    if [[ $kind == bridge ]]; then
        valid_port "$GOST_HTTP_PORT" && [[ $GOST_HTTP_PORT != "$SOCKS_PORT" ]] ||
            fail "Set GOST_HTTP_PORT to a port different from SOCKS_PORT."
        [[ $GOST_LOG_LEVEL =~ ^(warn|error|fatal)$ ]] || fail "Invalid bridge log level."
        LISTEN_PORT=$GOST_HTTP_PORT
        return
    fi
    LISTEN_PORT=$SOCKS_PORT
    [[ $SSH_USER =~ ^[a-z_][a-z0-9_-]*$ && $SSH_SERVER =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] ||
        fail "Set SSH_USER and SSH_SERVER to a valid user and host."
    SSH_KEY_FILE=${SSH_KEY_FILE/#\~/$HOME}
    [[ $SSH_KEY_FILE == /* ]] || fail "SSH_KEY_FILE must be an absolute path or start with ~/."
    if [[ -n $SSH_JUMP || -n $SSH_JUMP_HOST_KEY_SHA256 ]]; then
        [[ -n $SSH_JUMP && -n $SSH_JUMP_HOST_KEY_SHA256 ]] ||
            fail "Set both SSH_JUMP (user@host[,user@host...]) and matching SHA256 host key fingerprints."
        local -a jumps fps
        local i
        IFS=',' read -r -a jumps <<< "$SSH_JUMP"
        IFS=',' read -r -a fps <<< "$SSH_JUMP_HOST_KEY_SHA256"
        [[ $SSH_JUMP != *, && $SSH_JUMP_HOST_KEY_SHA256 != *, && ${#jumps[@]} -eq ${#fps[@]} ]] ||
            fail "Provide one SHA256 host key fingerprint per SSH_JUMP hop."
        for ((i=0; i<${#jumps[@]}; i++)); do
            [[ ${jumps[i]} =~ ^[a-z_][a-z0-9_-]*@[A-Za-z0-9][A-Za-z0-9.-]*$ &&
               ${fps[i]} =~ ^SHA256:[A-Za-z0-9+/]+$ ]] ||
                fail "Set each SSH_JUMP hop (user@host) and its SHA256 host key fingerprint."
        done
    fi
}

prepare_runtime() {
    if [[ $kind == bridge ]]; then
        GOST_BIN=$(bash "$script_dir/check-gost.sh") || exit 1
        return
    fi
    [[ -n $SSH_JUMP ]] || return 0
    local -a jumps fps
    local i line actual lines=""
    IFS=',' read -r -a jumps <<< "$SSH_JUMP"
    IFS=',' read -r -a fps <<< "$SSH_JUMP_HOST_KEY_SHA256"
    for ((i=0; i<${#jumps[@]}; i++)); do
        line=$(ssh-keyscan -T 5 -t ed25519 "${jumps[i]#*@}" 2>/dev/null |
            awk '$2 == "ssh-ed25519" && !seen++ { print }') || fail "Could not read the jump host key."
        [[ -n $line ]] || fail "Could not read the jump host key."
        actual=$(printf '%s\n' "$line" | ssh-keygen -lf - | awk '{ print $2 }')
        [[ $actual == "${fps[i]}" ]] || fail "Jump host fingerprint mismatch."
        lines="${lines:+${lines}$'\n'}${line}"
    done
    JUMP_KEY_LINE=$lines
}

write_runtime() {
    local variable
    {
        printf '#!/bin/bash\nset -eu\n'
        for variable in kind name label domain instance LISTEN_PORT SSH_USER SSH_SERVER SSH_KEY_FILE SSH_JUMP JUMP_KEY_LINE GOST_BIN SOCKS_PORT GOST_LOG_LEVEL WATCHDOG_INTERVAL WATCHDOG_INTERVAL_BATTERY WATCHDOG_FAILURES WATCHDOG_TIMEOUT WATCHDOG_BACKOFF_INITIAL WATCHDOG_BACKOFF_MAX WATCHDOG_BACKOFF_RESET WATCHDOG_RESTART_LIMIT WATCHDOG_RESTART_WINDOW WATCHDOG_URL WATCHDOG_FALLBACK_URL LOG_CAP_BYTES LOG_CAP_INTERVAL LOG_CAP_KEEP_LINES; do
            printf '%s=%q\n' "$variable" "${!variable}"
        done
        cat "$script_dir/profile-platform.sh" "$script_dir/profile-health.sh" "$script_dir/profile-runtime.sh"
    } > "$1"
    chmod 700 "$1"
}

write_job() {
    local job="$1" mode="$2" scheduling="$3" arg=""
    [[ -z $mode ]] || arg="<string>$mode</string>"
    local logfile
    logfile=$(xml "$instance/$job.log")
    cat > "$agents/$job.plist.next" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$job</string>
<key>ProgramArguments</key><array><string>$(xml "$active")</string>$arg</array>
<key>RunAtLoad</key><true/>
$scheduling
<key>ThrottleInterval</key><integer>5</integer>
<key>StandardOutPath</key><string>$logfile</string>
<key>StandardErrorPath</key><string>$logfile</string>
</dict></plist>
PLIST
    mv -f "$agents/$job.plist.next" "$agents/$job.plist"
}

start_job() {
    if loaded "$1"; then
        launchctl kickstart -k "$domain/$1"
    else
        launchctl bootstrap "$domain" "$agents/$1.plist"
    fi
}

remove_job() {
    if loaded "$1"; then
        launchctl bootout "$domain/$1" || return
    fi
    rm -f -- "$agents/$1.plist"
}

# A successful launchctl command only proves the request reached launchd.
wait_listener() {
    local port="$1" old_pid="${2:-}" attempt pid
    for ((attempt=0; attempt<12; attempt++)); do
        pid=$(job_pid "$label")
        if [[ $pid != "$old_pid" ]] && owns_port "$pid" "$port"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

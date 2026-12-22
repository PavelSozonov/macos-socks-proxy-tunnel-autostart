#!/bin/bash
set -eu
umask 077

script_dir=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/profile-lib.sh disable=SC1091
source "$script_dir/profile-lib.sh"
# shellcheck source=scripts/profile-platform.sh disable=SC1091
source "$script_dir/profile-platform.sh"

locked=0
if [[ ${1:-} == --locked ]]; then locked=1; shift; fi
operation=${1:-}
kind=${2:-}
name=${3:-}
config=${4:-}
[[ $kind == tunnel || $kind == bridge ]] || fail "Select a tunnel or bridge."
[[ $name =~ ^[a-z0-9][a-z0-9-]{0,47}$ ]] || fail "Use a profile name with lowercase letters, digits and hyphens."

label="macos-tunnel.$kind.$name"
domain="gui/$(id -u)"
root="$HOME/Library/Application Support/macos-tunnel"
agents="$HOME/Library/LaunchAgents"
instance="$root/$kind/$name"
active="$instance/applied.sh"
source_file="$instance/config-path"
lock="$root/.lock"

applied_label() {
    sed -n 's/^label=\(.*\)$/\1/p' "$active"
}

if [[ -f $active ]]; then
    saved_label=$(applied_label)
    [[ -n $saved_label ]] && label="$saved_label"
fi

# Hold an OS lock for each write, including the listener check and rollback.
case $operation in
    install|restart|reconnect|uninstall|install-watchdog|uninstall-watchdog|install-log-cap|uninstall-log-cap)
        if (( ! locked )); then
            mkdir -p "$root"
            with_profile_lock "$lock" bash "$script_dir/profile.sh" --locked "$@"
            exit
        fi
        ;;
esac

get_source() {
    if [[ -z $config && -f $source_file ]]; then
        IFS= read -r config < "$source_file"
    fi
    [[ -n $config ]] || fail "Supply CONFIG=/path/to/profile.conf."
    [[ $config == /* ]] || config="$PWD/$config"
    [[ $config != *$'\n'* ]] || fail "Newlines are not supported in configuration paths."
}

applied_port() {
    sed -n 's/^LISTEN_PORT=\([0-9][0-9]*\)$/\1/p' "$active"
}

load_applied_check_settings() {
    local line key val
    # Used by check_profile / probe sourced from profile-health.sh.
    # shellcheck disable=SC2034
    LISTEN_PORT="" SOCKS_PORT="" WATCHDOG_TIMEOUT="6"
    # shellcheck disable=SC2034
    WATCHDOG_URL="http://www.google.com/generate_204"
    # shellcheck disable=SC2034
    WATCHDOG_FALLBACK_URL="https://www.cloudflare.com/cdn-cgi/trace"
    while IFS= read -r line; do
        [[ $line == '# Shared by '* ]] && break
        case $line in
            LISTEN_PORT=*|SOCKS_PORT=*|WATCHDOG_TIMEOUT=*|WATCHDOG_URL=*|WATCHDOG_FALLBACK_URL=*)
                key=${line%%=*}
                val=${line#*=}
                val=$(printf '%s' "$val" | sed 's/\\\([^\\]\)/\1/g')
                printf -v "$key" '%s' "$val"
                ;;
        esac
    done < "$active"
    if [[ -z $LISTEN_PORT && $kind == tunnel ]]; then
        LISTEN_PORT="$SOCKS_PORT"
    fi
}

require_applied() { [[ -x $active ]] || fail "Profile $name is not installed."; }

apply_log_cap() {
    local interval="$1" job="$label.log-cap" plist="$agents/$label.log-cap.plist"
    if [[ -f $plist ]]; then
        if grep -Fq "<key>StartInterval</key><integer>$interval</integer>" "$plist"; then
            if ! loaded "$job"; then start_job "$job"; fi
            return
        fi
        cp -p "$plist" "$plist.previous" || return 1
        if loaded "$job" && ! launchctl bootout "$domain/$job"; then
            rm -f -- "$plist.previous"
            return 1
        fi
    fi
    if write_job "$job" log-cap "<key>StartInterval</key><integer>$interval</integer>" &&
       start_job "$job"; then
        rm -f -- "$plist.previous"
        return
    fi
    if [[ -f $plist.previous ]]; then
        mv -f "$plist.previous" "$plist"
        start_job "$job" || printf '%s
' "Could not restore the previous log cap schedule." >&2
    else
        rm -f -- "$plist"
    fi
    return 1
}

apply_profile() {
    local pid owners existing=0 saved_port previous_pid snapshot saved_label="$label" renamed=0 had_log_cap=0
    get_source
    read_config "$config"
    label="$LABEL_PREFIX.$kind.$name"
    for snapshot in "$root"/{tunnel,bridge}/*/applied.sh; do
        [[ -f $snapshot && $snapshot != "$active" ]] || continue
        if grep -Fqx "LISTEN_PORT=$LISTEN_PORT" "$snapshot"; then
            fail "Local port $LISTEN_PORT is reserved by another installed profile."
        fi
    done
    if [[ -f $active ]]; then
        existing=1
        saved_port=$(applied_port)
        pid=$(job_pid "$saved_label")
        if [[ $label != "$saved_label" ]]; then
            renamed=1
        fi
    else
        pid=$(job_pid "$label")
    fi
    owners=$(port_owners "$LISTEN_PORT" | awk '{ print $1 }' | sort -u)
    if [[ -n $owners && $owners != "$pid" ]]; then
        fail "Local port $LISTEN_PORT is already in use."
    fi
    if (( ! existing || renamed )); then
        local job
        for job in "$label" "$label.watchdog" "$label.log-cap"; do
            if [[ -e $agents/$job.plist ]] || loaded "$job"; then
                fail "A service with this label already exists."
            fi
        done
    fi
    prepare_runtime
    mkdir -p "$instance" "$agents"
    write_runtime "$instance/applied.next"
    if (( existing )); then
        cp -p "$active" "$instance/applied.previous"
        [[ -f $agents/$saved_label.log-cap.plist ]] && had_log_cap=1
        if (( renamed )); then
            write_job "$label" "" '<key>KeepAlive</key><true/>'
        fi
    else
        write_job "$label" "" '<key>KeepAlive</key><true/>'
    fi
    mv -f "$instance/applied.next" "$active"
    # The watchdog uses the same snapshot at launch. Refresh it before changing
    # the listener so it cannot probe a stale port while the job is starting.
    local watchdog_running=0
    if loaded "$saved_label.watchdog"; then
        watchdog_running=1
        if ! launchctl bootout "$domain/$saved_label.watchdog"; then
            mv -f "$instance/applied.previous" "$active"
            if (( renamed )); then rm -f -- "$agents/$label.plist"; fi
            fail "Could not pause the watchdog. Profile left unchanged."
        fi
    fi
    if (( renamed )) && loaded "$saved_label"; then
        if ! launchctl bootout "$domain/$saved_label"; then
            mv -f "$instance/applied.previous" "$active"
            rm -f -- "$agents/$label.plist"
            if (( watchdog_running )); then start_job "$saved_label.watchdog"; fi
            fail "Could not unload the previous service. Profile left unchanged."
        fi
    fi
    if start_job "$label" && wait_listener "$LISTEN_PORT" "$pid" &&
       { (( ! had_log_cap )) || apply_log_cap "$LOG_CAP_INTERVAL"; }; then
        printf '%s\n' "$config" > "$source_file"
        rm -f -- "$instance/applied.previous"
        if (( renamed )); then
            if (( had_log_cap )); then remove_job "$saved_label.log-cap" || true; fi
            rm -f -- "$agents/$saved_label.plist"
            if (( watchdog_running )); then
                rm -f -- "$agents/$saved_label.watchdog.plist"
                write_job "$label.watchdog" watchdog '<key>KeepAlive</key><true/>'
                start_job "$label.watchdog"
            fi
        elif (( watchdog_running )); then
            start_job "$label.watchdog"
        fi
        printf '%s is listening on 127.0.0.1:%s\n' "$label" "$LISTEN_PORT"
        return
    fi

    if (( existing )); then
        if (( renamed )); then
            remove_job "$label.log-cap" || true
            remove_job "$label" || true
            label="$saved_label"
        fi
        mv -f "$instance/applied.previous" "$active"
        previous_pid=$(job_pid "$label")
        if start_job "$label" && wait_listener "$saved_port" "$previous_pid"; then
            if (( watchdog_running )); then start_job "$label.watchdog"; fi
            fail "New settings failed to start. Previous settings restored."
        fi
        fail "New settings failed and the previous listener did not return."
    fi
    remove_job "$label" || fail "New profile failed and could not be unloaded."
    rm -f -- "$active" "$instance/bridge.yml" "$instance/jump-known-hosts"
    fail "New profile did not start a listener."
}

case $operation in
    install) apply_profile ;;
    restart) require_applied; apply_profile ;;
    reconnect)
        require_applied
        pid=$(job_pid "$label")
        if ! start_job "$label" || ! wait_listener "$(applied_port)" "$pid"; then
            fail "Profile $name did not reopen its listener."
        fi
        ;;
    status)
        if loaded "$label"; then
            printf '%s loaded\n' "$label"
        else
            printf '%s not loaded\n' "$label"
        fi
        for service in "$label.watchdog" "$label.log-cap"; do
            if loaded "$service"; then printf '%s loaded\n' "$service"; fi
        done
        ;;
    logs) require_applied; exec tail -f "$instance/$label.log" ;;
    check)
        require_applied
        load_applied_check_settings
        # shellcheck source=scripts/profile-health.sh disable=SC1091
        source "$script_dir/profile-health.sh"
        check_profile
        ;;
    install-watchdog)
        [[ $kind == tunnel ]] || fail "A watchdog monitors a SOCKS tunnel."
        require_applied
        write_job "$label.watchdog" watchdog '<key>KeepAlive</key><true/>'
        start_job "$label.watchdog"
        ;;
    install-log-cap)
        require_applied
        interval=$(sed -n 's/^LOG_CAP_INTERVAL=\([0-9][0-9]*\)$/\1/p' "$active")
        apply_log_cap "$interval" || fail "Could not apply the log cap schedule."
        ;;
    uninstall-watchdog|uninstall-log-cap)
        remove_job "$label.${operation#uninstall-}"
        ;;
    uninstall)
        require_applied
        if ! remove_job "$label.watchdog" || ! remove_job "$label.log-cap" || ! remove_job "$label"; then
            fail "Could not unload one of the selected profile's jobs."
        fi
        rm -f -- "$active" "$source_file" "$instance/bridge.yml" "$instance/jump-known-hosts"
        ;;
    *) fail "Unknown profile operation." ;;
esac

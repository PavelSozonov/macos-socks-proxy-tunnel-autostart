#!/bin/bash
set -eu
umask 077

script_dir=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/profile-lib.sh
source "$script_dir/profile-lib.sh"
# shellcheck source=scripts/profile-platform.sh
source "$script_dir/profile-platform.sh"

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

# Serialize competing port claims and updates among named profiles.
lock_profiles() {
    mkdir -p "$root"
    mkdir "$lock" 2>/dev/null || fail "Another profile operation is running. Try again shortly."
    trap 'rmdir "$lock"' EXIT
}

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

require_applied() { [[ -x $active ]] || fail "Profile $name is not installed."; }

apply_profile() {
    local pid owners existing=0 saved_port previous_pid
    get_source
    read_config "$config"
    lock_profiles
    pid=$(job_pid "$label")
    owners=$(port_owners "$LISTEN_PORT" | awk '{ print $1 }' | sort -u)
    if [[ -n $owners && $owners != "$pid" ]]; then
        fail "Local port $LISTEN_PORT is already in use."
    fi
    if [[ -f $active ]]; then
        existing=1
        saved_port=$(applied_port)
    else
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
    else
        write_job "$label" "" '<key>KeepAlive</key><true/>'
    fi
    mv -f "$instance/applied.next" "$active"
    # The watchdog uses the same snapshot at launch. Refresh it before changing
    # the listener so it cannot probe a stale port while the job is starting.
    local watchdog_running=0
    if loaded "$label.watchdog"; then
        watchdog_running=1
        if ! launchctl bootout "$domain/$label.watchdog"; then
            mv -f "$instance/applied.previous" "$active"
            fail "Could not pause the watchdog. Profile left unchanged."
        fi
    fi
    if start_job "$label" && wait_listener "$LISTEN_PORT" "$pid"; then
        printf '%s\n' "$config" > "$source_file"
        rm -f -- "$instance/applied.previous"
        if (( watchdog_running )); then start_job "$label.watchdog"; fi
        printf '%s is listening on 127.0.0.1:%s\n' "$label" "$LISTEN_PORT"
        return
    fi

    if (( existing )); then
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
        lock_profiles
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
        exec "$active" check
        ;;
    install-watchdog)
        [[ $kind == tunnel ]] || fail "A watchdog monitors a SOCKS tunnel."
        require_applied
        lock_profiles
        write_job "$label.watchdog" watchdog '<key>KeepAlive</key><true/>'
        start_job "$label.watchdog"
        ;;
    install-log-cap)
        require_applied
        lock_profiles
        interval=$(sed -n 's/^LOG_CAP_INTERVAL=\([0-9][0-9]*\)$/\1/p' "$active")
        write_job "$label.log-cap" log-cap "<key>StartInterval</key><integer>$interval</integer>"
        start_job "$label.log-cap"
        ;;
    uninstall-watchdog|uninstall-log-cap)
        lock_profiles
        remove_job "$label.${operation#uninstall-}"
        ;;
    uninstall)
        lock_profiles
        require_applied
        if ! remove_job "$label.watchdog" || ! remove_job "$label.log-cap" || ! remove_job "$label"; then
            fail "Could not unload one of the selected profile's jobs."
        fi
        rm -f -- "$active" "$source_file" "$instance/bridge.yml" "$instance/jump-known-hosts"
        ;;
    *) fail "Unknown profile operation." ;;
esac

#!/bin/bash
# Shared by the profile manager and self-contained launchd jobs.
# shellcheck disable=SC2154

job_pid() {
    launchctl print "$domain/$1" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'
}

port_owners() {
    lsof -nP "-iTCP:$1" -sTCP:LISTEN -Fpn 2>/dev/null |
        awk '/^p/ { pid=substr($0, 2) } /^n/ { print pid,substr($0, 2) }'
}

owns_port() {
    local pid="$1" port="$2"
    [[ -n $pid ]] && port_owners "$port" |
        awk -v pid="$pid" -v address="127.0.0.1:$port" '$1 == pid && $2 == address { ok=1 } END { exit !ok }'
}

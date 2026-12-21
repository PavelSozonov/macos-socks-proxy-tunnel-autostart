#!/bin/bash
# Appended to each installed profile. Its variables come from validated literals.
# shellcheck disable=SC2154

run_tunnel() {
    local args=(-D "127.0.0.1:$LISTEN_PORT" -C -N
        -o ServerAliveInterval=30 -o ServerAliveCountMax=2
        -o ExitOnForwardFailure=yes -o TCPKeepAlive=yes
        -o ConnectionAttempts=1 -o BatchMode=yes -o IdentitiesOnly=yes
        -o StrictHostKeyChecking=yes -i "$SSH_KEY_FILE")
    if [[ -n $SSH_JUMP ]]; then
        local jump_program
        printf '%s\n' "$JUMP_KEY_LINE" > "$instance/jump-known-hosts"
        printf -v jump_program '%q' "$instance/applied.sh"
        args+=(-o "ProxyCommand=${jump_program//%/%%} jump %h %p")
    fi
    exec ssh -o ConnectTimeout=10 "${args[@]}" "$SSH_USER@$SSH_SERVER"
}

run_jump() {
    local known_hosts target_hop="$SSH_JUMP"
    local -a jump_args=()
    known_hosts=$(printf '%s' "$instance/jump-known-hosts" | sed 's/[\\"]/\\&/g')
    if [[ $SSH_JUMP == *,* ]]; then
        jump_args=(-J "${SSH_JUMP%,*}")
        target_hop="${SSH_JUMP##*,}"
    fi
    exec ssh -q -F /dev/null -o ConnectTimeout=10 -i "$SSH_KEY_FILE" \
        -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes \
        -o GlobalKnownHostsFile=/dev/null -o UpdateHostKeys=no \
        -o "UserKnownHostsFile=\"${known_hosts//%/%%}\"" \
        -o ConnectionAttempts=1 ${jump_args[@]+"${jump_args[@]}"} \
        -W "[$1]:$2" "$target_hop"
}

run_bridge() {
    cat > "$instance/bridge.yml" <<YAML
log:
  level: $GOST_LOG_LEVEL
  format: json
services:
  - name: bridge
    addr: 127.0.0.1:$LISTEN_PORT
    handler:
      type: http
      chain: upstream
    listener:
      type: tcp
chains:
  - name: upstream
    hops:
      - name: local
        nodes:
          - name: socks
            addr: 127.0.0.1:$SOCKS_PORT
            connector:
              type: socks5
            dialer:
              type: tcp
YAML
    exec "$GOST_BIN" -C "$instance/bridge.yml"
}

run_log_cap() {
    local file size
    for file in "$instance/$label.log" "$instance/$label.watchdog.log" "$instance/$label.log-cap.log"; do
        [[ -f $file ]] || continue
        size=$(stat -f%z "$file") || continue
        if (( size > LOG_CAP_BYTES )); then
            tail -n "$LOG_CAP_KEEP_LINES" "$file" > "$file.prev"
            : > "$file"
        fi
    done
}

umask 077
case ${1:-run} in
    run) if [[ $kind == tunnel ]]; then run_tunnel; else run_bridge; fi ;;
    jump) run_jump "$2" "$3" ;;
    log-cap) run_log_cap ;;
    check) check_profile ;;
    watchdog) run_watchdog "${2:-0}" ;;
    watchdog-restart) watchdog_restart "$2" "$3" ;;
    *) exit 64 ;;
esac

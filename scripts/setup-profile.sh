#!/bin/bash
# Interactive and flag-driven profile setup helper for macOS named tunnels and HTTP bridges.
set -eu
umask 077

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_dir=$(cd "$script_dir/.." && pwd)

fail() { printf '%s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'USAGE'
Usage: setup-profile.sh [options]

Interactive by default (run `make setup`). Supply flags and `--non-interactive`
for scripted setup without prompts.

Options:
  --name NAME              Profile name (lowercase letters, digits, hyphens)
  --label-prefix PREFIX    launchd label prefix (default: macos-tunnel)
  --user USER              SSH username
  --server HOST            SSH destination hostname or IP
  --key-file PATH          SSH private key path (default: ~/.ssh/id_ed25519)
  --jump HOPS              Optional comma-separated SSH_JUMP hops (user@host,...)
  --jump-fp FINGERPRINTS   Comma-separated SHA256 fingerprints matching --jump
  --socks-port PORT        Local SOCKS5 port (default: 8090)
  --http-port PORT         Optional local HTTP bridge port (e.g. 8118; empty = skip bridge)
  --log-level LEVEL        Bridge log level: warn|error|fatal (default: warn)
  --config-dir DIR         Config directory (default: ~/.config/macos-tunnel)
  --install                Install and start launchd jobs after writing config
  --no-install             Only write config file, do not install jobs
  --dry-run                Print the plan without writing files or changing services
  --force                  Overwrite existing config file without asking
  --non-interactive        Fail instead of prompting for missing values
  -h, --help               Show this help
USAGE
}

name=""
label_prefix=""
label_prefix_set=0
ssh_user=""
ssh_server=""
ssh_key_file=""
ssh_jump=""
ssh_jump_fp=""
socks_port=""
http_port=""
http_port_set=0
log_level="warn"
log_level_set=0
config_dir="$HOME/.config/macos-tunnel"
app_support="$HOME/Library/Application Support/macos-tunnel"
install_mode=""
dry_run=0
force=0
non_interactive=0
applied=0
tmp_file=""

cleanup() {
    if [[ -n $tmp_file ]]; then
        rm -f -- "$tmp_file"
    fi
}
on_interrupt() {
    if (( ! applied )); then
        printf '\nAborted. No files or services were changed.\n' >&2
    fi
    exit 130
}
trap cleanup EXIT
trap on_interrupt INT TERM

while (( $# > 0 )); do
    case $1 in
        --name) name=${2:-}; shift 2 ;;
        --label-prefix) label_prefix=${2:-}; label_prefix_set=1; shift 2 ;;
        --user) ssh_user=${2:-}; shift 2 ;;
        --server) ssh_server=${2:-}; shift 2 ;;
        --key-file) ssh_key_file=${2:-}; shift 2 ;;
        --jump) ssh_jump=${2:-}; shift 2 ;;
        --jump-fp) ssh_jump_fp=${2:-}; shift 2 ;;
        --socks-port) socks_port=${2:-}; shift 2 ;;
        --http-port) http_port=${2:-}; http_port_set=1; shift 2 ;;
        --log-level) log_level=${2:-}; log_level_set=1; shift 2 ;;
        --config-dir) config_dir=${2:-}; shift 2 ;;
        --install) install_mode="yes"; shift ;;
        --no-install) install_mode="no"; shift ;;
        --dry-run) dry_run=1; shift ;;
        --force) force=1; shift ;;
        --non-interactive) non_interactive=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) fail "Unknown option: $1 (use --help)" ;;
    esac
done

used_ports=""
existing_summary=""

is_valid_port() {
    [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

add_used_port() {
    local p="$1"
    if is_valid_port "$p" && [[ " $used_ports " != *" $p "* ]]; then
        used_ports="${used_ports:+${used_ports} }${p}"
    fi
}

read_kv_from_file() {
    local file="$1" target_key="$2" line key value result=""
    [[ -f $file && -r $file ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
        [[ $line == *=* ]] || continue
        key=${line%%=*}
        value=${line#*=}
        if [[ $key == "$target_key" ]]; then
            result="$value"
        fi
    done < "$file"
    printf '%s' "$result"
}

scan_existing_profiles() {
    local f pname sp hp lp seen=" " entry
    local -a names=()
    for f in "$config_dir"/*.conf; do
        [[ -f $f && -r $f ]] || continue
        pname=$(basename "$f" .conf)
        if [[ $seen != *" $pname "* ]]; then
            seen="${seen}${pname} "
            names+=("$pname")
        fi
        sp=$(read_kv_from_file "$f" SOCKS_PORT)
        hp=$(read_kv_from_file "$f" GOST_HTTP_PORT)
        add_used_port "$sp"
        add_used_port "$hp"
    done
    for f in "$app_support"/tunnel/*/applied.sh; do
        [[ -f $f && -r $f ]] || continue
        pname=$(basename "$(dirname "$f")")
        if [[ $seen != *" $pname "* ]]; then
            seen="${seen}${pname} "
            names+=("$pname")
        fi
        sp=$(read_kv_from_file "$f" SOCKS_PORT)
        lp=$(read_kv_from_file "$f" LISTEN_PORT)
        add_used_port "$sp"
        add_used_port "$lp"
    done
    for f in "$app_support"/bridge/*/applied.sh; do
        [[ -f $f && -r $f ]] || continue
        sp=$(read_kv_from_file "$f" SOCKS_PORT)
        lp=$(read_kv_from_file "$f" LISTEN_PORT)
        add_used_port "$sp"
        add_used_port "$lp"
    done
    local i
    for ((i=0; i<${#names[@]}; i++)); do
        pname="${names[i]}"
        sp=""
        hp=""
        if [[ -f $config_dir/$pname.conf && -r $config_dir/$pname.conf ]]; then
            sp=$(read_kv_from_file "$config_dir/$pname.conf" SOCKS_PORT)
            hp=$(read_kv_from_file "$config_dir/$pname.conf" GOST_HTTP_PORT)
        fi
        if [[ -z $sp && -f $app_support/tunnel/$pname/applied.sh ]]; then
            sp=$(read_kv_from_file "$app_support/tunnel/$pname/applied.sh" SOCKS_PORT)
        fi
        if [[ -z $hp && -f $app_support/bridge/http-$pname/applied.sh ]]; then
            hp=$(read_kv_from_file "$app_support/bridge/http-$pname/applied.sh" LISTEN_PORT)
        fi
        is_valid_port "$sp" || sp=""
        is_valid_port "$hp" || hp=""
        if [[ -n $sp && -n $hp ]]; then
            entry="$pname ($sp/$hp)"
        elif [[ -n $sp ]]; then
            entry="$pname ($sp)"
        else
            entry="$pname"
        fi
        existing_summary="${existing_summary:+${existing_summary}, }${entry}"
    done
}

next_free_port() {
    local p="$1" extra="${2:-}"
    while (( p <= 65535 )); do
        if [[ " $used_ports $extra " != *" $p "* ]]; then
            printf '%s' "$p"
            return
        fi
        p=$((p + 1))
    done
    printf '%s' "$1"
}

scan_existing_profiles

if (( ! non_interactive )) && [[ -n $existing_summary ]]; then
    printf 'Existing profiles: %s — untouched unless selected.\n' "$existing_summary"
fi

prompt() {
    local var_name="$1" label="$2" default_val="${3:-}" answer=""
    if (( non_interactive )); then
        if [[ -z ${!var_name} && -n $default_val ]]; then
            printf -v "$var_name" '%s' "$default_val"
        fi
        return
    fi
    if [[ -n ${!var_name} ]]; then
        return
    fi
    if [[ -n $default_val ]]; then
        printf '%s [%s]: ' "$label" "$default_val"
    else
        printf '%s: ' "$label"
    fi
    IFS= read -r answer || answer=""
    if [[ -z $answer ]]; then
        answer="$default_val"
    fi
    printf -v "$var_name" '%s' "$answer"
}

confirm() {
    local question="$1" default_yn="${2:-n}" hint="[y/N]" answer=""
    [[ $default_yn == y ]] && hint="[Y/n]"
    printf '%s %s: ' "$question" "$hint"
    if ! IFS= read -r answer && [[ -z $answer ]]; then
        return 1
    fi
    [[ -z $answer ]] && answer="$default_yn"
    [[ $answer =~ ^[Yy]$ ]]
}

prompt name "Profile name (e.g. home, work)" ""
[[ $name =~ ^[a-z0-9][a-z0-9-]{0,47}$ ]] ||
    fail "Use a profile name with lowercase letters, digits and hyphens."

if [[ -n $label_prefix ]]; then
    [[ $label_prefix =~ ^[a-z0-9][a-z0-9.-]*[a-z0-9]$ && $label_prefix != *..* ]] ||
        fail "Set LABEL_PREFIX to lowercase letters, digits, dots and hyphens."
fi

config_file="$config_dir/$name.conf"
existing_config=0
existing_label_prefix=""
existing_ssh_user=""
existing_ssh_server=""
existing_ssh_key_file=""
existing_ssh_jump=""
existing_ssh_jump_fp=""
existing_socks_port=""
existing_http_port=""
existing_log_level=""
preserved_keys=()
preserved_vals=()

if [[ -f $config_file && -r $config_file ]]; then
    existing_config=1
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
        [[ $line == *=* ]] || continue
        key=${line%%=*}
        value=${line#*=}
        case $key in
            LABEL_PREFIX) existing_label_prefix="$value" ;;
            SSH_USER) existing_ssh_user="$value" ;;
            SSH_SERVER) existing_ssh_server="$value" ;;
            SSH_KEY_FILE) existing_ssh_key_file="$value" ;;
            SSH_JUMP) existing_ssh_jump="$value" ;;
            SSH_JUMP_HOST_KEY_SHA256) existing_ssh_jump_fp="$value" ;;
            SOCKS_PORT) existing_socks_port="$value" ;;
            GOST_HTTP_PORT) existing_http_port="$value" ;;
            GOST_LOG_LEVEL) existing_log_level="$value" ;;
            WATCHDOG_INTERVAL|WATCHDOG_INTERVAL_BATTERY|WATCHDOG_FAILURES|WATCHDOG_TIMEOUT|WATCHDOG_BACKOFF_INITIAL|WATCHDOG_BACKOFF_MAX|WATCHDOG_BACKOFF_RESET|WATCHDOG_RESTART_LIMIT|WATCHDOG_RESTART_WINDOW|WATCHDOG_URL|WATCHDOG_FALLBACK_URL|LOG_CAP_BYTES|LOG_CAP_INTERVAL|LOG_CAP_KEEP_LINES)
                found_idx=-1
                for ((i=0; i<${#preserved_keys[@]}; i++)); do
                    if [[ ${preserved_keys[i]} == "$key" ]]; then
                        found_idx=$i
                        break
                    fi
                done
                if (( found_idx >= 0 )); then
                    preserved_vals[found_idx]="$value"
                else
                    preserved_keys+=("$key")
                    preserved_vals+=("$value")
                fi
                ;;
        esac
    done < "$config_file"
fi

default_ssh_user=""
default_ssh_server=""
# shellcheck disable=SC2088
default_ssh_key_file="~/.ssh/id_ed25519"
default_socks_port="8090"
if (( ! non_interactive )); then
    if (( existing_config )); then
        default_ssh_user="$existing_ssh_user"
        default_ssh_server="$existing_ssh_server"
        [[ -n $existing_ssh_key_file ]] && default_ssh_key_file="$existing_ssh_key_file"
        default_socks_port="${existing_socks_port:-$(next_free_port 8090)}"
    else
        default_socks_port=$(next_free_port 8090)
    fi
fi

prompt ssh_user "SSH user" "$default_ssh_user"
prompt ssh_server "SSH server hostname or IP" "$default_ssh_server"
[[ $ssh_user =~ ^[a-z_][a-z0-9_-]*$ && $ssh_server =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] ||
    fail "Set SSH_USER and SSH_SERVER to a valid user and host."

prompt ssh_key_file "SSH private key path" "$default_ssh_key_file"
[[ $ssh_key_file =~ ^(/|~/) ]] ||
    fail "SSH_KEY_FILE must be an absolute path or start with ~/."

if (( ! non_interactive )) && [[ -z $ssh_jump ]]; then
    if (( existing_config )) && [[ -n $existing_ssh_jump ]]; then
        prompt ssh_jump "SSH jump host / bastion (optional, 'none' to clear)" "$existing_ssh_jump"
        [[ $ssh_jump == none ]] && ssh_jump=""
    else
        prompt ssh_jump "SSH jump host / bastion (optional, Enter to connect directly)" ""
    fi
fi

if [[ -n $ssh_jump ]]; then
    IFS=',' read -r -a hops <<< "$ssh_jump"
    [[ $ssh_jump != *, ]] || fail "SSH_JUMP must not end with a trailing comma."
    for hop in "${hops[@]}"; do
        [[ $hop =~ ^[a-z_][a-z0-9_-]*@[A-Za-z0-9][A-Za-z0-9.-]*$ ]] ||
            fail "Invalid SSH_JUMP hop: $hop (expected user@host)."
    done
    if [[ -z $ssh_jump_fp ]] && (( ! non_interactive && existing_config )) &&
       [[ $ssh_jump == "$existing_ssh_jump" && -n $existing_ssh_jump_fp ]]; then
        ssh_jump_fp="$existing_ssh_jump_fp"
    fi
    if [[ -z $ssh_jump_fp ]]; then
        if (( non_interactive )); then
            fail "Non-interactive mode requires --jump-fp matching --jump."
        fi
        printf 'Scanning ED25519 host keys for SSH_JUMP hops...\n'
        scanned_fps=""
        for hop in "${hops[@]}"; do
            host="${hop#*@}"
            line=$(ssh-keyscan -T 5 -t ed25519 "$host" 2>/dev/null |
                awk '$2 == "ssh-ed25519" && !seen++ { print }') || fail "Could not scan jump host $host."
            [[ -n $line ]] || fail "No ED25519 host key returned by $host."
            fp=$(printf '%s\n' "$line" | ssh-keygen -lf - | awk '{ print $2 }')
            printf '  %s -> %s\n' "$host" "$fp"
            scanned_fps="${scanned_fps:+${scanned_fps},}${fp}"
        done
        confirm "Trust these jump host fingerprints?" n ||
            fail "Aborted: jump host fingerprints not confirmed."
        ssh_jump_fp="$scanned_fps"
    else
        IFS=',' read -r -a fps <<< "$ssh_jump_fp"
        [[ $ssh_jump_fp != *, && ${#hops[@]} -eq ${#fps[@]} ]] ||
            fail "Provide one SHA256 host key fingerprint per SSH_JUMP hop."
        for fp in "${fps[@]}"; do
            [[ $fp =~ ^SHA256:[A-Za-z0-9+/]+$ ]] ||
                fail "Invalid SHA256 fingerprint: $fp"
        done
    fi
fi

prompt socks_port "Local SOCKS5 port" "$default_socks_port"
if ! [[ $socks_port =~ ^[1-9][0-9]{0,4}$ ]] || (( socks_port > 65535 )); then
    fail "Set SOCKS_PORT to a port from 1 to 65535."
fi

if (( ! non_interactive && ! http_port_set )); then
    if (( existing_config )) && [[ -n $existing_http_port ]]; then
        prompt http_port "Local HTTP proxy port (optional, 'none' to skip)" "$existing_http_port"
        [[ $http_port == none ]] && http_port=""
    else
        suggested_http_port=$(next_free_port 8118 "$socks_port")
        prompt http_port "Local HTTP proxy port (optional, e.g. $suggested_http_port, Enter to skip)" ""
    fi
fi
if [[ -n $http_port ]]; then
    if ! [[ $http_port =~ ^[1-9][0-9]{0,4}$ ]] || (( http_port > 65535 )) || [[ $http_port == "$socks_port" ]]; then
        fail "Set GOST_HTTP_PORT to a port from 1 to 65535 different from SOCKS_PORT."
    fi
    [[ $log_level =~ ^(warn|error|fatal)$ ]] || fail "Invalid bridge log level."
fi

if (( ! label_prefix_set )) && [[ -n $existing_label_prefix ]]; then
    [[ $existing_label_prefix =~ ^[a-z0-9][a-z0-9.-]*[a-z0-9]$ && $existing_label_prefix != *..* ]] ||
        fail "Existing LABEL_PREFIX in $config_file is invalid."
    label_prefix="$existing_label_prefix"
fi
if (( ! log_level_set )) && [[ -n $http_port && $existing_log_level =~ ^(warn|error|fatal)$ ]]; then
    log_level="$existing_log_level"
fi

render_config() {
    if [[ -n $label_prefix && $label_prefix != macos-tunnel ]]; then
        printf 'LABEL_PREFIX=%s\n' "$label_prefix"
    fi
    printf 'SSH_USER=%s\n' "$ssh_user"
    printf 'SSH_SERVER=%s\n' "$ssh_server"
    printf 'SSH_KEY_FILE=%s\n' "$ssh_key_file"
    if [[ -n $ssh_jump ]]; then
        printf 'SSH_JUMP=%s\n' "$ssh_jump"
        printf 'SSH_JUMP_HOST_KEY_SHA256=%s\n' "$ssh_jump_fp"
    fi
    printf 'SOCKS_PORT=%s\n' "$socks_port"
    if [[ -n $http_port ]]; then
        printf 'GOST_HTTP_PORT=%s\n' "$http_port"
        printf 'GOST_LOG_LEVEL=%s\n' "$log_level"
    fi
    local i
    for ((i=0; i<${#preserved_keys[@]}; i++)); do
        printf '%s=%s\n' "${preserved_keys[i]}" "${preserved_vals[i]}"
    done
}

if [[ ! -e $config_file ]]; then
    config_action="create"
elif [[ -f $config_file ]] && render_config | cmp -s -- - "$config_file"; then
    config_action="unchanged"
else
    config_action="update"
fi

do_install=0
if [[ $install_mode == yes ]]; then
    do_install=1
elif [[ $install_mode == no ]]; then
    do_install=0
elif (( ! non_interactive )); then
    do_install=1
fi

if (( do_install )); then
    if [[ -n $http_port ]]; then
        services_summary="tunnel ($name on 127.0.0.1:$socks_port), watchdog, log-cap, http-$name (127.0.0.1:$http_port)"
    else
        services_summary="tunnel ($name on 127.0.0.1:$socks_port), watchdog, log-cap"
    fi
else
    services_summary="none (--no-install)"
fi

print_plan() {
    printf '\nPlan:\n'
    printf '  Config:   %s (%s)\n' "$config_action" "$config_file"
    printf '  Services: %s\n' "$services_summary"
    if (( existing_config )) && [[ -n $existing_http_port && -z $http_port ]]; then
        printf '  Note:     Any existing HTTP bridge stays loaded until removed via: make uninstall-http-proxy BRIDGE=http-%s\n' "$name"
    fi
    printf '  Scope:    Other installed profiles will not be touched.\n'
}

if (( dry_run )); then
    print_plan
    printf 'Dry run: no files or services were changed.\n'
    exit 0
fi

if (( non_interactive )); then
    if [[ $config_action == update && $force -eq 0 ]]; then
        fail "Config file already exists: $config_file (pass --force to overwrite)."
    fi
else
    print_plan
    if [[ $config_action == update && $force -eq 0 ]]; then
        confirm "Apply changes?" n || fail "Aborted. No files or services were changed."
    elif (( do_install )); then
        confirm "Apply and start services?" y || fail "Aborted. No files or services were changed."
    else
        confirm "Apply this plan?" y || fail "Aborted. No files or services were changed."
    fi
fi

applied=1
if [[ $config_action == unchanged ]]; then
    printf 'Config unchanged: %s\n' "$config_file"
else
    mkdir -p "$config_dir"
    chmod 700 "$config_dir"
    tmp_file=$(mktemp "$config_dir/.${name}.conf.XXXXXX")
    render_config > "$tmp_file"
    chmod 600 "$tmp_file"
    mv -f -- "$tmp_file" "$config_file"
    tmp_file=""
    printf 'Wrote %s\n' "$config_file"
fi

if (( do_install )); then
    check_name_width=10
    if (( ${#name} > check_name_width )); then
        check_name_width=${#name}
    fi
    if [[ -n $http_port ]]; then
        bridge_name="http-$name"
        if (( ${#bridge_name} > check_name_width )); then
            check_name_width=${#bridge_name}
        fi
        bash "$script_dir/check-gost.sh" >/dev/null
    fi
    make --no-print-directory -C "$repo_dir" install-tunnel   TUNNEL="$name" CONFIG="$config_file"
    make --no-print-directory -C "$repo_dir" install-watchdog TUNNEL="$name"
    make --no-print-directory -C "$repo_dir" install-log-cap  TUNNEL="$name"
    CHECK_NAME_WIDTH="$check_name_width" make --no-print-directory -C "$repo_dir" check TUNNEL="$name"
    if [[ -n $http_port ]]; then
        make --no-print-directory -C "$repo_dir" install-http-proxy BRIDGE="$bridge_name" CONFIG="$config_file"
        make --no-print-directory -C "$repo_dir" install-log-cap    BRIDGE="$bridge_name"
        CHECK_NAME_WIDTH="$check_name_width" make --no-print-directory -C "$repo_dir" check BRIDGE="$bridge_name"
    fi
fi

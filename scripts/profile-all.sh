#!/bin/bash
set -eu

script_dir=$(cd "$(dirname "$0")" && pwd)
operation=${1:-}
root="$HOME/Library/Application Support/macos-tunnel"

case $operation in
    status|check) kinds=(tunnel bridge) ;;
    reconnect) kinds=(tunnel) ;;
    *)
        printf '%s\n' "Usage: profile-all.sh status|reconnect|check" >&2
        exit 1
        ;;
esac

max_name_width=10
if [[ $operation == check ]]; then
    for kind in "${kinds[@]}"; do
        for applied in "$root/$kind"/*/applied.sh; do
            [[ -f $applied ]] || continue
            name=$(basename "$(dirname "$applied")")
            if (( ${#name} > max_name_width )); then
                max_name_width=${#name}
            fi
        done
    done
fi

found=0
rc=0
for kind in "${kinds[@]}"; do
    for applied in "$root/$kind"/*/applied.sh; do
        [[ -f $applied ]] || continue
        found=1
        name=$(basename "$(dirname "$applied")")
        if [[ $operation == check ]]; then
            if ! CHECK_NAME_WIDTH="$max_name_width" bash "$script_dir/profile.sh" "$operation" "$kind" "$name"; then
                rc=1
            fi
        else
            if ! bash "$script_dir/profile.sh" "$operation" "$kind" "$name"; then
                rc=1
            fi
        fi
    done
done

if (( ! found )); then
    printf '%s\n' "No named profiles installed."
    [[ $operation == status ]] && exit 0
    exit 1
fi
exit "$rc"

# Reproducible CLI demo for README.md (run from repo root: vhs docs/demo.tape)
# Uses an in-shell mock function so rendering never touches ~/.config/macos-tunnel
# or ~/Library/LaunchAgents on the host machine.

Output docs/assets/demo.gif

Set Shell "bash"
Set FontSize 15
Set Width 1020
Set Height 560
Set Padding 20
Set WindowBar Colorful
Set BorderRadius 10
Set Framerate 15
Set TypingSpeed 65ms
Set Theme "Catppuccin Mocha"

Hide
Type `export PS1='\[\e[38;5;114m\]❯\[\e[0m\] '`
Enter
Type `make() { case "$1" in`
Enter
Type `  setup)`
Enter
Type `    printf 'Profile name (e.g. home, work): '; read -r _n`
Enter
Type `    printf 'SSH user: '; read -r _u`
Enter
Type `    printf 'SSH server hostname or IP: '; read -r _s`
Enter
Type `    printf 'SSH private key path [~/.ssh/id_ed25519]: '; read -r _k`
Enter
Type `    printf 'SSH jump host / bastion (optional, Enter to connect directly): '; read -r _j`
Enter
Type `    printf 'Local SOCKS5 port [8090]: '; read -r _sp`
Enter
Type `    printf 'Local HTTP proxy port (optional, e.g. 8118, Enter to skip): '; read -r _hp`
Enter
Type `    _sp="${_sp:-8090}"; _hp="${_hp:-8118}"`
Enter
Type `    printf '\nPlan:\n'`
Enter
Type `    printf '  Config:   create (~/.config/macos-tunnel/%s.conf)\n' "$_n"`
Enter
Type `    printf '  Services: tunnel (%s on 127.0.0.1:%s), watchdog, log-cap, http-%s (127.0.0.1:%s)\n' "$_n" "$_sp" "$_n" "$_hp"`
Enter
Type `    printf '  Scope:    Other installed profiles will not be touched.\n'`
Enter
Type `    printf 'Apply and start services? [Y/n]: '; read -r _ok`
Enter
Type `    sleep 0.4`
Enter
Type `    printf 'Wrote ~/.config/macos-tunnel/%s.conf\n' "$_n"`
Enter
Type `    printf 'macos-tunnel.tunnel.%s is listening on 127.0.0.1:%s\n' "$_n" "$_sp"`
Enter
Type `    printf '✓ %-10s  %-6s %-17s OK  (142 ms)\n' "$_n" "SOCKS5" "(127.0.0.1:$_sp)"`
Enter
Type `    sleep 0.3`
Enter
Type `    printf 'macos-tunnel.bridge.http-%s is listening on 127.0.0.1:%s\n' "$_n" "$_hp"`
Enter
Type `    printf '✓ %-10s  %-6s %-17s OK  (151 ms)\n' "http-$_n" "HTTP" "(127.0.0.1:$_hp)"`
Enter
Type `    ;;`
Enter
Type `  status|status-all)`
Enter
Type `    printf '%s loaded\n' macos-tunnel.tunnel.eu-1 macos-tunnel.tunnel.eu-1.watchdog macos-tunnel.tunnel.eu-1.log-cap macos-tunnel.bridge.http-eu-1 macos-tunnel.bridge.http-eu-1.log-cap`
Enter
Type `    ;;`
Enter
Type `  check|check-all)`
Enter
Type `    sleep 0.4`
Enter
Type `    printf '✓ %-10s  %-6s %-17s OK  (142 ms)\n' "eu-1" "SOCKS5" "(127.0.0.1:8090)"`
Enter
Type `    printf '✓ %-10s  %-6s %-17s OK  (151 ms)\n' "http-eu-1" "HTTP" "(127.0.0.1:8118)"`
Enter
Type `    ;;`
Enter
Type `esac; }`
Enter
Type `clear`
Enter
Sleep 200ms
Show

Sleep 500ms
Type "make setup"
Enter
Sleep 450ms

Type "eu-1"
Sleep 450ms
Enter
Sleep 450ms

Type "tunnel"
Sleep 450ms
Enter
Sleep 450ms

Type "vpn.example.com"
Sleep 450ms
Enter
Sleep 450ms

Enter
Sleep 500ms

Enter
Sleep 500ms

Sleep 200ms
Enter
Sleep 500ms

Type "8118"
Sleep 450ms
Enter
Sleep 2200ms

Enter
Sleep 2500ms

Type "make status"
Enter
Sleep 2800ms

Type "make check"
Enter
Sleep 4800ms

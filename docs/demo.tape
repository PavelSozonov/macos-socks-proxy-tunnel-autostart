# Reproducible CLI demo for README.md (run from repo root: vhs docs/demo.tape)
# Uses an in-shell mock function so rendering never touches ~/.config/macos-tunnel
# or ~/Library/LaunchAgents on the host machine.

Output docs/assets/demo.gif

Set Shell "bash"
Set FontSize 16
Set Width 900
Set Height 520
Set Padding 20
Set WindowBar Colorful
Set BorderRadius 10
Set Framerate 15
Set TypingSpeed 40ms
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
Type `    printf 'Local SOCKS5 port [19080]: '; read -r _sp`
Enter
Type `    printf 'Local HTTP proxy port (optional, Enter to skip HTTP bridge): '; read -r _hp`
Enter
Type `    printf 'Wrote ~/.config/macos-tunnel/%s.conf\n' "$_n"`
Enter
Type `    printf 'Install and start background services now? [Y/n]: '; read -r _ok`
Enter
Type `    sleep 0.25`
Enter
Type `    printf '\033[32m✓\033[0m Installed tunnel, watchdog, http-proxy, log-cap\n'`
Enter
Type `    printf '  SOCKS5  127.0.0.1:%s  |  HTTP  127.0.0.1:%s\n' "${_sp:-19080}" "${_hp:-8118}"`
Enter
Type `    ;;`
Enter
Type `  status|status-all)`
Enter
Type `    printf '  %-38s \033[32mloaded\033[0m\n' macos-tunnel.tunnel.eu-1 macos-tunnel.tunnel.eu-1.watchdog macos-tunnel.tunnel.eu-1.log-cap macos-tunnel.bridge.http-eu-1 macos-tunnel.bridge.http-eu-1.log-cap`
Enter
Type `    ;;`
Enter
Type `  check|check-all)`
Enter
Type `    sleep 0.25`
Enter
Type `    printf '  \033[32m✓\033[0m eu-1      SOCKS5 (127.0.0.1:8090)  \033[32mOK\033[0m\n'`
Enter
Type `    printf '  \033[32m✓\033[0m http-eu-1 HTTP   (127.0.0.1:8118)  \033[32mOK\033[0m\n'`
Enter
Type `    ;;`
Enter
Type `esac; }`
Enter
Type `clear`
Enter
Sleep 200ms
Show

Sleep 350ms
Type "make setup"
Enter
Sleep 250ms

Type "eu-1"
Enter
Sleep 150ms

Type "tunnel"
Enter
Sleep 150ms

Type "vpn.example.com"
Enter
Sleep 150ms

Enter
Sleep 150ms

Enter
Sleep 150ms

Type "8090"
Enter
Sleep 150ms

Type "8118"
Enter
Sleep 250ms

Enter
Sleep 1200ms

Type "make status"
Enter
Sleep 1500ms

Type "make check"
Enter
Sleep 3400ms

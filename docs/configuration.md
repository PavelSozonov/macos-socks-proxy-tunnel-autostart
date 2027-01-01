# Configuration Reference

All settings live outside Git in per-profile files under `~/.config/macos-tunnel/<name>.conf` (`chmod 700` directory, `chmod 600` files). Files use literal `KEY=value` lines (blank lines and `#` comments are ignored) with no shell expansion or quoting.

## Variables

| Variable | Description | Default | Scope |
|----------|-------------|---------|-------|
| `SSH_USER` | SSH username | *(required for tunnel)* | Tunnel |
| `SSH_SERVER` | Destination server hostname or IP | *(required for tunnel)* | Tunnel |
| `SSH_KEY_FILE` | Path to SSH private key (absolute or `~/...`) | `~/.ssh/id_ed25519` | Tunnel |
| `SSH_JUMP` | Optional SSH relay (`user@host` or comma-separated multi-hop chain). Uses the same client key for all hops | unset | Tunnel |
| `SSH_JUMP_HOST_KEY_SHA256` | Verified ED25519 `SHA256:` fingerprint(s) matching `SSH_JUMP` (required when `SSH_JUMP` is set) | unset | Tunnel |
| `SOCKS_PORT` | Local loopback SOCKS5 port (`127.0.0.1`) | `8090` | Tunnel & bridge |
| `GOST_HTTP_PORT` | Local loopback HTTP proxy port (`127.0.0.1`, must differ from `SOCKS_PORT`) | `8118` *(optional in `make setup`)* | HTTP bridge |
| `GOST_LOG_LEVEL` | Bridge log verbosity: `warn`, `error`, or `fatal` | `warn` | HTTP bridge |
| `WATCHDOG_INTERVAL` | Seconds between health checks on AC power | `3` | Watchdog |
| `WATCHDOG_INTERVAL_BATTERY` | Seconds between health checks on battery power | `60` | Watchdog |
| `WATCHDOG_URL` | Primary HTTP(S) URL fetched through SOCKS5 as a health check | `http://www.google.com/generate_204` | Watchdog |
| `WATCHDOG_FALLBACK_URL` | Secondary URL checked before restarting so a single-target hiccup does not bounce a healthy tunnel | `https://www.cloudflare.com/cdn-cgi/trace` | Watchdog |
| `WATCHDOG_FAILURES` | Consecutive probe failures before restarting the tunnel | `3` | Watchdog |
| `WATCHDOG_TIMEOUT` | Per-probe `curl` timeout in seconds | `6` | Watchdog |
| `WATCHDOG_BACKOFF_INITIAL` | Initial cooldown in seconds after a watchdog-triggered restart (doubles on repeated restarts) | `30` | Watchdog |
| `WATCHDOG_BACKOFF_MAX` | Maximum exponential backoff cooldown in seconds (must be `>= WATCHDOG_BACKOFF_INITIAL`) | `300` | Watchdog |
| `WATCHDOG_BACKOFF_RESET` | Continuous healthy seconds required before backoff resets to `WATCHDOG_BACKOFF_INITIAL` (`0` resets on first healthy probe) | `300` | Watchdog |
| `WATCHDOG_RESTART_LIMIT` | Maximum watchdog-triggered restarts allowed within `WATCHDOG_RESTART_WINDOW` (`0` disables the rolling rate limit) | `4` | Watchdog |
| `WATCHDOG_RESTART_WINDOW` | Rolling window in seconds used for `WATCHDOG_RESTART_LIMIT` | `900` | Watchdog |
| `LOG_CAP_BYTES` | Maximum log size in bytes before in-place truncation | `104857600` (100 MiB) | Log cap |
| `LOG_CAP_INTERVAL` | Seconds between log-size checks | `300` | Log cap |
| `LOG_CAP_KEEP_LINES` | Trailing lines copied to `<log>.prev` right before truncation | `2000` | Log cap |
| `LABEL_PREFIX` | Reverse-DNS `launchd` label prefix (`<LABEL_PREFIX>.<kind>.<name>`) | `macos-tunnel` | All jobs |

> **Tip for multi-hop or high-latency links:** On chained `SSH_JUMP` relays or jittery paths where transient packet loss causes probe timeouts, you can raise `WATCHDOG_TIMEOUT` (e.g. `10`), `WATCHDOG_FAILURES` (e.g. `4`), `WATCHDOG_BACKOFF_INITIAL` (e.g. `60`), and `WATCHDOG_BACKOFF_MAX` (e.g. `600`), or tighten `WATCHDOG_RESTART_LIMIT` (e.g. `3`) per profile without affecting faster direct tunnels.

## Switching an Existing Tunnel to an SSH Relay

To route an existing tunnel through an SSH relay without changing client proxy ports:

1. Add `SSH_JUMP` and `SSH_JUMP_HOST_KEY_SHA256` to `~/.config/macos-tunnel/<name>.conf`.
2. Apply the change:
   ```bash
   make restart TUNNEL=<name>
   ```

The installer scans and verifies every relay hop's ED25519 host key against `SSH_JUMP_HOST_KEY_SHA256` before touching the running service. If a fingerprint does not match, the active tunnel is left untouched. The destination server's existing `~/.ssh/known_hosts` entry remains in use, and `SOCKS_PORT` and `GOST_HTTP_PORT` stay unchanged.

## Component Targets

`make setup` installs a complete tunnel + watchdog + log-cap + optional HTTP bridge pair. You can also manage individual components directly:

| Command | Action |
|---------|--------|
| `make install-tunnel TUNNEL=<name> CONFIG=<path>` | Install or update an SSH SOCKS5 tunnel |
| `make install-http-proxy BRIDGE=<name> CONFIG=<path>` | Install or update a `gost` HTTP-to-SOCKS bridge (`brew install gost` verified up front) |
| `make install-watchdog TUNNEL=<name>` | Install the end-to-end auto-healing watchdog for a tunnel |
| `make install-log-cap TUNNEL=<name>` *(or `BRIDGE=<name>`)* | Install the in-place log size cap for a profile |
| `make uninstall-watchdog TUNNEL=<name>` | Unload only the watchdog job |
| `make uninstall-log-cap TUNNEL=<name>` *(or `BRIDGE=<name>`)* | Unload only the log-cap job |
| `make uninstall-http-proxy BRIDGE=<name>` | Unload the HTTP bridge and its log cap (keeps config and logs) |
| `make uninstall-tunnel TUNNEL=<name>` | Unload the tunnel, watchdog, and log cap (keeps config and logs) |
| `make check-gost` | Verify `gost` is installed and passes `gost -V` |

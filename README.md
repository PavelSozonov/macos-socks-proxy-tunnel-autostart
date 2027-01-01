# macOS SSH SOCKS Proxy Auto-Start

Turn `ssh -D` into a self-healing macOS background proxy — SOCKS5 + HTTP, surviving sleep, Wi-Fi swaps, and VPN toggles.

[![CI](https://github.com/PavelSozonov/macos-socks-proxy-tunnel-autostart/actions/workflows/ci.yml/badge.svg)](https://github.com/PavelSozonov/macos-socks-proxy-tunnel-autostart/actions/workflows/ci.yml)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon-000000?logo=apple&logoColor=white)
![Bash + launchd](https://img.shields.io/badge/built%20with-Bash%20%2B%20launchd-4EAA25?logo=gnubash&logoColor=white)

`ssh -D` is easy; keeping it alive is not. After sleep, Wi-Fi changes, or VPN toggles, the `ssh` process often stays *half-dead* — still running, passing no traffic, never restarted. This repo turns it into a managed background stack:

- **Starts on login, restarts on crash** — native `launchd` agents keep tunnels up with no open terminal window.
- **Heals half-dead tunnels** — an active watchdog sends real traffic through SOCKS5 and restarts stuck sessions in ~30 s worst-case (~6 s on hard reset, battery-aware).
- **HTTP bridge included** — a stateless [gost](https://github.com/go-gost/gost) bridge exposes the same tunnel as HTTP (for Docker Desktop and HTTP-only apps).
- **Multi-node profiles & relays** — run independent tunnels, bridges, and multi-hop `SSH_JUMP` bastions with zero personal data in Git.

![CLI demo showing make setup, make status, and make check](docs/assets/demo.gif)

## Quick Start

Requires macOS built-ins (`ssh`, `launchd`, `curl`), passwordless SSH key access to a server (recommended: create a [forward-only server account](docs/server-setup.md)), and `gost` for the HTTP bridge.

```bash
brew install gost
git clone https://github.com/PavelSozonov/macos-socks-proxy-tunnel-autostart.git
cd macos-socks-proxy-tunnel-autostart
make setup
```

`make setup` prompts for profile name, SSH host, optional jump host (with ED25519 fingerprint verification), and local ports, writes `~/.config/macos-tunnel/<name>.conf`, and installs the `launchd` services:

- **SOCKS5 proxy:** `socks5://127.0.0.1:8090` *(default `SOCKS_PORT`)*
- **HTTP proxy:** `http://127.0.0.1:8118` *(optional `GOST_HTTP_PORT`; forwards through SOCKS5)*

## Everyday Commands

**Check if your tunnels are alive:** run **`make check`** — it sends real traffic through every installed SOCKS5 and HTTP proxy (`exit 0` means all tunnels are passing traffic). Use **`make status`** to see whether `launchd` agents are loaded (`loaded` only confirms the PID exists, not that traffic is flowing).

**Safe to re-run `make setup`:** it lists existing profiles up front, defaults to the next free port for new profiles (or current settings for an existing one), previews the exact plan, and makes zero changes until you confirm (or run `bash scripts/setup-profile.sh --dry-run` for a read-only preview).

| Command | Action |
|---------|--------|
| `make setup` | Guided wizard to create a profile and install its services |
| `make status` | Show `launchd` status for all installed profiles *(or `TUNNEL=<name>` / `BRIDGE=<name>`)* |
| `make check` | Run end-to-end traffic health checks for all profiles *(or `TUNNEL=` / `BRIDGE=`)* |
| `make reconnect` | Reconnect all tunnels without reloading config edits *(or `TUNNEL=<name>`)* |
| `make logs TUNNEL=<name>` | Tail logs for a tunnel *(or `BRIDGE=http-<name>`)* |
| `make restart TUNNEL=<name>` | Apply config edits and restart with automatic rollback on failure |
| `make uninstall-tunnel TUNNEL=<name>` | Unload a tunnel and its watchdog/log-cap *(or `uninstall-http-proxy BRIDGE=...`)* |

`make status-all`, `make check-all`, and `make reconnect-all` remain available as explicit aliases. Run `make help` for all targets.

## How It Works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/architecture-dark.svg">
  <img src="docs/assets/architecture-light.svg" alt="Architecture diagram: Apps connect to loopback SOCKS5 (:8090) or gost HTTP bridge (:8118), forwarding over ssh -D to your server and the Internet, supervised by a launchd watchdog and in-place log cap">
</picture>

Local listeners bind strictly to loopback (`127.0.0.1`). `ssh -D` carries SOCKS5 traffic to your server (directly or via `SSH_JUMP`), while stateless `gost` translates HTTP requests into the same SOCKS5 port. A separate `launchd` watchdog sends real `curl` probes every 3 s when plugged in (60 s on battery), restarts `ssh` after 3 consecutive failures (plus a fallback URL check), guards against flapping restart storms with sustained-health exponential backoff and a rolling restart rate limit, and pairs with an in-place log cap (100 MiB) so logs never fill the disk.

## Browser & Docker Desktop Setup

<details>
<summary>Configure Chrome/Firefox (SwitchyOmega) and Docker Desktop</summary>

- **Browser (SwitchyOmega / Firefox):** set Protocol `SOCKS5`, Server `127.0.0.1`, Port `8090` (or your `SOCKS_PORT`), and optionally add auto-switch domain rules.
- **Docker Desktop:** open **Settings → Resources → Proxies**, enable Manual proxy configuration, and set both Web Server (HTTP) and Secure Web Server (HTTPS) to `http://127.0.0.1:8118` (or your `GOST_HTTP_PORT`).

</details>

## Documentation

- [Server Setup](docs/server-setup.md) — least-privilege, forward-only SSH user (`restrict,port-forwarding`, `sshd_config`).
- [Multi-Node & Bastion Profiles](docs/multi-node.md) — `~/.config/macos-tunnel/`, fresh Mac bootstrap, `LABEL_PREFIX`, multi-hop `SSH_JUMP`, `tunnel-reset`.
- [Configuration Reference](docs/configuration.md) — all `SSH_*`, `SOCKS_PORT`, `GOST_*`, `WATCHDOG_*`, `LOG_CAP_*`, and `LABEL_PREFIX` variables and component targets.
- [Architecture & Resilience](docs/architecture.md) — measured watchdog trade-offs, in-place log truncation, `GOST_LOG_LEVEL=warn`, SSH keepalives, and `launchctl` commands.
- [Troubleshooting](docs/troubleshooting.md) — `gost` crash on Apple M5 Pro / M5 Max (nightly workaround) and `gost: not found` after Migration Assistant.

## Development

CI runs [pre-commit](https://pre-commit.com) (`trailing-whitespace`, YAML, `shellcheck`, `gitleaks`, timeout checks) and the profile unit tests on every push and PR. Run them locally with `make lint` and `python3 -B -m unittest discover -s tests` (install hooks once via `brew install pre-commit && pre-commit install`).

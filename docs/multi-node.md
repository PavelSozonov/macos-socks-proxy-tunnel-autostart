# Multi-Node & Bastion Profiles

Run one or many independent SOCKS5 tunnels, HTTP bridges, and single- or multi-hop SSH relays side by side. Each profile has its own name, local config file, `launchd` jobs, and logs.

## Profile Files

Store profile configs outside the Git checkout under `~/.config/macos-tunnel/` (`chmod 700` on the directory, `chmod 600` on files).

Profiles use literal `KEY=value` lines (blank lines and `#` comments are ignored). Values are read as written, with no shell expansion or quoting. Keep real hosts, usernames, key paths, and port assignments out of committed files.

One combined file can configure both a tunnel and its HTTP bridge (`TUNNEL` ignores `GOST_*` keys and `BRIDGE` ignores `SSH_*` keys; separate files are also supported):

```text
# ~/.config/macos-tunnel/eu-1.conf
LABEL_PREFIX=com.example.net
SSH_USER=tunnel
SSH_SERVER=vpn.example.com
SSH_KEY_FILE=~/.ssh/id_ed25519
SOCKS_PORT=8090
GOST_HTTP_PORT=8118
GOST_LOG_LEVEL=warn
```

Install the profile components individually:

```bash
CFG="$HOME/.config/macos-tunnel/eu-1.conf"
make install-tunnel     TUNNEL=eu-1      CONFIG="$CFG"
make install-watchdog   TUNNEL=eu-1
make install-log-cap    TUNNEL=eu-1
make install-http-proxy BRIDGE=http-eu-1 CONFIG="$CFG"
make install-log-cap    BRIDGE=http-eu-1
```

## Guided & Scripted Setup

For guided single-node setup (prompts for profile name, SSH host, optional jump host with automatic ED25519 fingerprint scan/confirmation, and local ports before writing `~/.config/macos-tunnel/<name>.conf` and installing services), run:

```bash
make setup
```

`scripts/setup-profile.sh` also accepts CLI flags for scripted provisioning or custom `LABEL_PREFIX`:

```bash
bash scripts/setup-profile.sh --non-interactive \
  --name eu-1 \
  --label-prefix com.example.net \
  --user tunnel \
  --server vpn.example.com \
  --key-file ~/.ssh/id_ed25519 \
  --socks-port 8090 \
  --http-port 8118 \
  --install
```

Run `bash scripts/setup-profile.sh --help` for all options (`--jump`, `--jump-fp`, `--log-level`, `--config-dir`, `--dry-run`, `--no-install`, `--force`).

## Fresh macOS Setup (Multiple Nodes)

To bootstrap several independent tunnel + HTTP bridge pairs on a new Mac:

1. **Install dependencies and SSH keys**:
   ```bash
   brew install gost
   ```
   Place your SSH private key in `~/.ssh/<key>` (`chmod 600`) and ensure every destination server's host key is present in `~/.ssh/known_hosts`.

2. **Clone this repository**:
   ```bash
   git clone https://github.com/PavelSozonov/macos-socks-proxy-tunnel-autostart.git ~/projects/macos-socks-proxy-tunnel-autostart
   ```

3. **Create one combined config per node** under `~/.config/macos-tunnel/` (`chmod 700` dir, `chmod 600` files), e.g. `node-a.conf` (`SOCKS_PORT=8090`, `GOST_HTTP_PORT=8118`) and `node-b.conf` (`SOCKS_PORT=8091`, `GOST_HTTP_PORT=8119`), optionally setting `LABEL_PREFIX` and single- or multi-hop `SSH_JUMP` + `SSH_JUMP_HOST_KEY_SHA256`.

4. **Install all profiles**:
   ```bash
   REPO="$HOME/projects/macos-socks-proxy-tunnel-autostart"
   for node in node-a node-b; do
     CFG="$HOME/.config/macos-tunnel/$node.conf"
     make -C "$REPO" install-tunnel     TUNNEL="$node"       CONFIG="$CFG"
     make -C "$REPO" install-watchdog   TUNNEL="$node"
     make -C "$REPO" install-log-cap    TUNNEL="$node"
     make -C "$REPO" install-http-proxy BRIDGE="http-$node"  CONFIG="$CFG"
     make -C "$REPO" install-log-cap    BRIDGE="http-$node"
   done
   ```

5. **Verify and add a shell shortcut** (`~/.zshrc`):
   ```bash
   make -C ~/projects/macos-socks-proxy-tunnel-autostart status
   make -C ~/projects/macos-socks-proxy-tunnel-autostart check
   ```

   ```zsh
   tunnel-reset() {
     local repo="$HOME/projects/macos-socks-proxy-tunnel-autostart"
     if (( $# == 0 )); then
       make -C "$repo" reconnect-all
     else
       local t rc=0
       for t in "$@"; do
         make -C "$repo" reconnect TUNNEL="$t" || rc=1
       done
       return "$rc"
     fi
   }
   ```

All tunnels, HTTP bridges, watchdogs, and log caps start automatically at login. To change settings later, edit `~/.config/macos-tunnel/<node>.conf` and run `make -C "$REPO" restart TUNNEL=<node>` (or `BRIDGE=http-<node>`).

## Shared Bridges & Custom `LABEL_PREFIX`

- **Shared SOCKS listeners**: an HTTP bridge can forward to any SOCKS5 listener on `127.0.0.1`. Several independent bridges can share the same `SOCKS_PORT` as long as each bridge has its own `GOST_HTTP_PORT` and name.
- **Custom `LABEL_PREFIX`**: set an optional `LABEL_PREFIX` (default: `macos-tunnel`, lowercase letters, digits, dots, and hyphens, e.g. `LABEL_PREFIX=com.example.net`) to customize the reverse-DNS `launchd` job labels (`<LABEL_PREFIX>.<kind>.<name>`). Changing `LABEL_PREFIX` and running `make restart` migrates the existing `launchd` jobs and removes the old plist files on success.

## Single- and Multi-Hop `SSH_JUMP`

Route a tunnel through one or more SSH bastions by setting `SSH_JUMP` and pinning each hop's ED25519 host key fingerprint in `SSH_JUMP_HOST_KEY_SHA256`:

```text
SSH_JUMP=tunnel@relay.example.com
SSH_JUMP_HOST_KEY_SHA256=SHA256:...
```

Multi-hop chains use comma-separated lists with a 1-to-1 match between hops and fingerprints:

```text
SSH_JUMP=tunnel@relay-1.example.com,tunnel@relay-2.example.com
SSH_JUMP_HOST_KEY_SHA256=SHA256:...,SHA256:...
```

The installer verifies every jump host's ED25519 key against `SSH_JUMP_HOST_KEY_SHA256` before replacing or restarting a running tunnel. The destination server's existing `~/.ssh/known_hosts` entry continues to be verified strictly.

## Managing & Recovering Profiles

- `make status TUNNEL=eu-1` / `make status BRIDGE=http-eu-1` — show the selected profile's jobs.
- `make check TUNNEL=eu-1` / `make check BRIDGE=http-eu-1` — verify the listener and run an end-to-end traffic probe.
- `make logs TUNNEL=eu-1` / `make logs BRIDGE=http-eu-1` — tail the main service log (watchdog and log-cap logs live alongside it in the same profile directory).
- `make restart TUNNEL=eu-1` / `make restart BRIDGE=http-eu-1` — apply edits from the config file. Port collisions are rejected up front; if the updated service fails to open its listener, the previous settings are restored automatically.
- `make status` / `make check` / `make reconnect` (or `status-all` / `check-all` / `reconnect-all`) — act across every installed profile (`reconnect` targets tunnels; bridges are stateless).
- `make uninstall-http-proxy BRIDGE=http-eu-1` / `make uninstall-tunnel TUNNEL=eu-1` — unload only that profile and its auxiliary jobs. Local config files and logs are retained.

### Quick Manual Reset (`reconnect`)

Use `make reconnect TUNNEL=eu-1` for a fast reset using the last applied settings (unfinished edits to the `.conf` file are not applied). HTTP bridges stay loaded and resume forwarding automatically once the tunnel is back.

For a single-profile alias:

```bash
alias tunnel-reset='make -C "$HOME/projects/macos-socks-proxy-tunnel-autostart" reconnect TUNNEL=eu-1'
```

### Watchdog Behavior

Each watchdog monitors one SOCKS tunnel:

- If the SOCKS socket is missing, it waits for `launchd` to restart `ssh` instead of colliding with it.
- If the socket is open but `WATCHDOG_URL` fails `WATCHDOG_FAILURES` times, it probes the independent `WATCHDOG_FALLBACK_URL` before restarting.
- Once a failure occurs, follow-up probes run at the AC cadence (`WATCHDOG_INTERVAL`) even on battery so recovery is not delayed by a full minute.
- Consecutive restarts back off exponentially (`WATCHDOG_BACKOFF_INITIAL` to `WATCHDOG_BACKOFF_MAX`, default `30 s` up to `300 s`) and only reset after sustained health (`WATCHDOG_BACKOFF_RESET`, default `300 s`), preventing a flapping link from bouncing SSH on every brief recovery.
- A rolling rate limit (`WATCHDOG_RESTART_LIMIT` restarts per `WATCHDOG_RESTART_WINDOW`, default `4` per `900 s`) caps restart storms during extended upstream instability. All thresholds can be tuned per profile (e.g., higher timeout/backoff on multi-hop `SSH_JUMP` relays). The log records how long recovery took when traffic resumes.

Managed plists live in `~/Library/LaunchAgents/`, and applied runtime scripts and logs live in `~/Library/Application Support/macos-tunnel/`. Both listeners bind strictly to `127.0.0.1`.

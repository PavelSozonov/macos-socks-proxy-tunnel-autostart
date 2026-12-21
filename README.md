# macOS SSH SOCKS Proxy Auto-Start

Set up an SSH SOCKS proxy on your Mac **once** and never touch it again.

`ssh -D` is easy; keeping it alive is not. The tunnel dies on reboot, sleep, Wi-Fi changes and VPN toggles — and often stays *half-dead*: the `ssh` process is still running but no traffic goes through, so nothing restarts it. This repo turns `ssh -D` into a self-healing background service:

- **Starts on login, restarts on failure** — managed by launchd, no terminal window to keep open
- **Detects half-dead tunnels** — a watchdog sends real traffic through the proxy and restarts the tunnel when it stops passing (recovery in ~35s; slower on battery to save power)
- **Works with apps that only speak HTTP** — a [gost](https://github.com/go-gost/gost) bridge exposes the same tunnel as an HTTP proxy (e.g. for Docker Desktop)
- **No personal data in the repo** — server, user, key and ports live in a git-ignored `.env`

```
app ── socks5://127.0.0.1:8090 ──▶ ssh -D ──▶ your server ──▶ internet
app ── http://127.0.0.1:8118 ──▶ gost ──┘
watchdog ── curl through socks5 every 3s ──▶ no response 3 times in a row? restart ssh -D
```

Requires macOS built-ins (`ssh`, `launchd`, `curl`), an SSH key that logs into your server without a password, and one Homebrew package: `brew install gost` for the HTTP bridge. Tested on macOS Sequoia 15+ (Apple Silicon).

## Quick Setup

**0.** On the server, create a forward-only SSH user — recommended, see
[docs/server-setup.md](docs/server-setup.md).

**1.** Copy the [environment example](env.example) to `.env` and set `SSH_USER`, `SSH_SERVER` and `SSH_KEY_FILE` in it:

```bash
cp env.example .env
vim .env
```

**2.** Install gost, then everything else — SOCKS tunnel, gost HTTP bridge, watchdog and log cap:

```bash
brew install gost
make install
```

`make install` checks for gost before touching anything and stops with a reminder to run `brew install gost` if it is missing, so a forgotten step never leaves a half-installed setup.

Or pick the parts you need:

| Command | Installs |
|---------|----------|
| `make install-tunnel` | SSH SOCKS tunnel |
| `make install-http-proxy` | HTTP-to-SOCKS bridge (needs `brew install gost` first) |
| `make install-watchdog` | auto-healing for a stuck tunnel (e.g. after VPN on/off) |
| `make install-log-cap` | keeps the service logs from growing without bound |
| `make help` | *(lists all targets)* |

The underlying scripts live in `scripts/` and can also be run directly.

`.env` is optional — all scripts use sensible defaults (`SOCKS_PORT=8090`, `GOST_HTTP_PORT=8118`). The SOCKS tunnel requires `SSH_USER` and `SSH_SERVER` to be set; gost works out of the box.

## Multiple tunnels and HTTP bridges

Use a distinct name for each SOCKS tunnel and each HTTP bridge. The original
commands without a name still manage the original services.

Create readable local configuration files outside the Git checkout. Named
profiles use literal `KEY=value` lines. They also accept blank lines and lines
starting with `#`. Values are read as written, without shell expansion or
quotes. Keep real hosts, usernames, key paths and local port assignments out
of committed files.

For example, one combined file `~/.config/macos-tunnel/sample.conf` can configure
both the SOCKS tunnel and its HTTP bridge (`TUNNEL` ignores `GOST_*` keys and
`BRIDGE` ignores `SSH_*` keys; separate files are also supported):

```text
LABEL_PREFIX=com.example.net
SSH_USER=tunnel
SSH_SERVER=ssh.example.test
SSH_KEY_FILE=~/.ssh/id_ed25519
SOCKS_PORT=19080
GOST_HTTP_PORT=19180
GOST_LOG_LEVEL=warn
```

```bash
CFG="$HOME/.config/macos-tunnel/sample.conf"
make install-tunnel     TUNNEL=sample      CONFIG="$CFG"
make install-watchdog   TUNNEL=sample
make install-log-cap    TUNNEL=sample
make install-http-proxy BRIDGE=http-sample CONFIG="$CFG"
make install-log-cap    BRIDGE=http-sample
```

### Fresh macOS setup (multiple nodes)

For guided single-node setup (prompts for profile name, SSH host, optional
jump host with automatic fingerprint scan/confirmation, and local ports before
creating `~/.config/macos-tunnel/<name>.conf` and installing services), run:

```bash
make setup
```

`scripts/setup-profile.sh` also accepts CLI flags (`--non-interactive`,
`--name`, `--label-prefix`, `--user`, `--server`, `--key-file`, `--jump`,
`--jump-fp`, `--socks-port`, `--http-port`, `--install`; see `--help`) for
custom `LABEL_PREFIX` or scripted provisioning.

To bootstrap several independent tunnel + HTTP bridge pairs on a new Mac:

1. **Install dependencies and SSH keys**:
   ```bash
   brew install gost
   ```
   Place your SSH private key in `~/.ssh/<key>` (`chmod 600`) and ensure every
   destination server's host key is present in `~/.ssh/known_hosts`.
2. **Clone this repository**:
   ```bash
   git clone https://github.com/PavelSozonov/macos-socks-proxy-tunnel-autostart.git ~/projects/macos-socks-proxy-tunnel-autostart
   ```
3. **Create one combined config per node** under `~/.config/macos-tunnel/` (`chmod 700` dir, `chmod 600` files), e.g. `node-a.conf` (`SOCKS_PORT=19080`, `GOST_HTTP_PORT=19180`) and `node-b.conf` (`SOCKS_PORT=19081`, `GOST_HTTP_PORT=19181`), optionally setting `LABEL_PREFIX` and single- or multi-hop `SSH_JUMP` + `SSH_JUMP_HOST_KEY_SHA256`.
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
   make -C ~/projects/macos-socks-proxy-tunnel-autostart status-all
   make -C ~/projects/macos-socks-proxy-tunnel-autostart check-all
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
   All tunnels, HTTP bridges, watchdogs, and log caps start automatically at
   login. To change settings later, edit `~/.config/macos-tunnel/<node>.conf`
   and run `make -C "$REPO" restart TUNNEL=<node>` (or `BRIDGE=http-<node>`).

An HTTP bridge can use any SOCKS listener on `127.0.0.1`, including an existing
tunnel installed by the original commands. Several independent bridges can
forward to the same SOCKS port. Each needs its own HTTP port and name.

Set an optional `LABEL_PREFIX` (default: `macos-tunnel`, lowercase letters,
digits, dots and hyphens, e.g. `LABEL_PREFIX=com.example.net`) in a profile
configuration file to customize the reverse-DNS launchd service labels
(`<LABEL_PREFIX>.<kind>.<name>`). Changing `LABEL_PREFIX` and running
`make restart` migrates the existing launchd jobs and removes the old plist
files on success.

- `make status TUNNEL=sample` or `make status BRIDGE=sample-web` shows the selected jobs.
- `make check TUNNEL=sample` or `make check BRIDGE=sample-web` tests the selected endpoint end to end.
- `make logs TUNNEL=sample` or `make logs BRIDGE=sample-web` tails the selected service log. The watchdog and log-cap jobs have separate logs in the same profile directory.
- Edit the local file and run `make restart TUNNEL=sample` or `make restart BRIDGE=sample-web` to apply the new settings. A port collision is rejected up front. If a changed service fails to open its listener, the command attempts to restore the previous settings and reports the result.
- `make status-all`, `make reconnect-all` and `make check-all` run across every installed named profile (`reconnect-all` targets tunnels; bridges are stateless).
- `make uninstall-http-proxy BRIDGE=sample-web` and `make uninstall-tunnel TUNNEL=sample` unload only that profile and its own auxiliary jobs. Local configuration files and logs are retained.

`SSH_JUMP` also accepts a comma-separated multi-hop chain (`user1@hop1,user2@hop2`), paired with a matching comma-separated list of pinned `SHA256:` host key fingerprints in `SSH_JUMP_HOST_KEY_SHA256`.

### Recovering a named tunnel

Use `make reconnect TUNNEL=sample` for a quick manual reset with the last
applied settings. This does not apply unfinished configuration edits. The
HTTP bridges stay loaded and use the tunnel once it is available again.
For a shell shortcut:

```bash
alias tunnel-reset='make -C "$HOME/path/to/macos-tunnel" reconnect TUNNEL=sample'
```

Each named watchdog checks one SOCKS tunnel. If the socket is missing, it
lets launchd recover the SSH job. If the socket is open but traffic repeatedly
fails, it tries the independent `WATCHDOG_FALLBACK_URL` before restarting. A
failure starts follow-up probes at the AC cadence, even on battery. Failed
restarts back off. The log records when end-to-end traffic resumes.

Named files support `SSH_KEY_FILE`, `SSH_JUMP` with
`SSH_JUMP_HOST_KEY_SHA256`, and the documented watchdog and log-cap settings.
Named bridges support `GOST_LOG_LEVEL` (`warn`, `error` or `fatal`). Both
listeners bind to loopback. Managed jobs and logs are under
`~/Library/LaunchAgents` and
`~/Library/Application Support/macos-tunnel/`, respectively.

## Requirements

- SSH key configured for passwordless connection to server — ideally a dedicated account that can only forward ports, see [docs/server-setup.md](docs/server-setup.md)
- Default SSH key path: `~/.ssh/id_ed25519`
- `brew install gost` for the HTTP proxy — the only non-built-in dependency. `make install` and `make install-http-proxy` refuse to run without it; `make install-tunnel` and `make install-watchdog` alone do not need it

## Configuration (.env)

| Variable | Description | Default |
|----------|-------------|---------|
| `SSH_USER` | SSH username | *(required for tunnel)* |
| `SSH_SERVER` | Server address | *(required for tunnel)* |
| `SSH_KEY_FILE` | Path to SSH private key | `~/.ssh/id_ed25519` |
| `SSH_JUMP` | Optional SSH relay as `user@host`; uses the same client key for both SSH hops | unset |
| `SSH_JUMP_HOST_KEY_SHA256` | Verified ED25519 fingerprint of the relay; required with `SSH_JUMP` | unset |
| `SOCKS_PORT` | SOCKS proxy port | `8090` |
| `GOST_HTTP_PORT` | HTTP proxy port (gost) | `8118` |
| `WATCHDOG_INTERVAL` | Seconds between watchdog health checks (on AC power) | `3` |
| `WATCHDOG_INTERVAL_BATTERY` | Same, on battery power (saves energy) | `60` |
| `WATCHDOG_URL` | URL fetched through the SOCKS proxy as a health check | `http://www.google.com/generate_204` |
| `WATCHDOG_FAILURES` | Consecutive failures before restarting the tunnel | `3` |
| `WATCHDOG_TIMEOUT` | Health check timeout in seconds | `8` |

To switch an existing tunnel to an SSH relay, update the client checkout,
set `SSH_JUMP` and `SSH_JUMP_HOST_KEY_SHA256` in `.env`, then run
`make install-tunnel`. The installer checks the relay's host key before it
replaces or restarts the service. The destination's existing `known_hosts`
entry remains in use. The SOCKS and HTTP proxy ports stay the same.

## Usage

After installation, services automatically start on system boot.

**SOCKS proxy:** `socks5://127.0.0.1:8090`

**HTTP proxy** (if gost installed): `http://127.0.0.1:8118`

### Useful Commands

| Command | Does |
|---------|------|
| `make status` | state of all services |
| `make logs` | tail all logs |
| `make restart` | restart the SSH tunnel now |
| `make check` | run the health check through the SOCKS proxy once |

Under the hood every part is a launchd agent. Replace `<service>` below with
`tunnel-proxy`, `gost-proxy` or `tunnel-watchdog`:

| Action | Command |
|--------|---------|
| Status | `launchctl print gui/$(id -u)/<service>` |
| Restart | `launchctl kickstart -k gui/$(id -u)/<service>` |
| Stop | `launchctl kill TERM gui/$(id -u)/<service>` |
| Logs | `tail -f ~/scripts/<service>.log` |

## Moving to a New Mac

Migration Assistant carries the services over: `~/scripts`, the launchd agents in
`~/Library/LaunchAgents`, `~/.ssh` and this repo with its `.env` all live in your
home folder, so the SOCKS tunnel and the watchdog come up on the first login of
the new machine. The one thing that does not migrate is `gost` — it is a Homebrew
binary outside your home folder, and `~/scripts/gost-proxy.sh` points at it by
absolute path. Until you reinstall it, port 8118 refuses connections and
`~/scripts/gost-proxy.log` fills with `gost: not found`.

Fix it by installing gost and regenerating the bridge, which also refreshes the
path in case the old Mac was Intel (`/usr/local/bin`) and the new one is Apple
Silicon (`/opt/homebrew/bin`):

```bash
brew install gost
make install-http-proxy
make status
```

Do not put a different proxy on 8118 (Privoxy, for example): it would take the
port gost needs and, with its default config, send traffic straight to the
internet instead of through the tunnel.

## Uninstall

```bash
make uninstall
```

Or individually: `make uninstall-tunnel`, `make uninstall-http-proxy`,
`make uninstall-watchdog`.

## HTTP Proxy (gost)

[gost](https://github.com/go-gost/gost) bridges HTTP to SOCKS for apps that don't support SOCKS natively (e.g., Docker Desktop free version).

It runs as a separate launchd service and can be installed/uninstalled independently from the SOCKS tunnel:

```bash
brew install gost
make install-http-proxy
```

Remove it with `make uninstall-http-proxy`.

The proxy chain: `http://127.0.0.1:8118` -> `socks5://127.0.0.1:8090` -> SSH tunnel -> internet.

### gost crashes on M5 Pro / M5 Max

gost 3.3.0 from Homebrew, the current release as of September 2026, dies at
startup on Macs with an Apple M5 Pro or M5 Max. Its `go-m1cpu` 0.1.6 dependency
reads a CPU-frequency property from IOKit that these chips do not expose and
dereferences the missing value. The crash happens in package init, before any
flag or config is read, so it looks the same from launchd and from a terminal:

```
SIGSEGV: segmentation violation
signal arrived during cgo execution
github.com/shoenig/go-m1cpu._Cfunc_initialize()
```

A base M5 still has the property, so the same binary runs there. `brew reinstall
gost` does not help: the bottle is the same. The fix (go-m1cpu 0.2.1) is in the
gost nightly builds since 2026-09-13 and not yet in a tagged release.

`make install` and `make install-http-proxy` run `gost -V` before installing
anything and stop with these instructions if it crashes. To fix it, replace the
Homebrew binary with a nightly build:

```bash
brew uninstall gost
cd ~/Downloads
curl -sSLO https://github.com/go-gost/gost/releases/download/v3.3.1-nightly.20260922/gost_3.3.1-nightly.20260922_darwin_arm64.tar.gz
tar xzf gost_3.3.1-nightly.20260922_darwin_arm64.tar.gz gost
mv gost /opt/homebrew/bin/gost
/opt/homebrew/bin/gost -V      # must print the version, not crash
make install-http-proxy
```

Newer nightlies are on the [releases page](https://github.com/go-gost/gost/releases)
(`darwin_arm64` archive). Homebrew will not touch a binary it did not install, so
`brew upgrade` leaves it alone. Once Homebrew ships a release newer than 3.3.0,
switch back with `rm /opt/homebrew/bin/gost && brew install gost`.

## Watchdog

launchd only restarts the tunnel when the `ssh` process **exits**. After toggling a VPN (or otherwise changing routes) the process often stays alive while the connection is half-dead, so SOCKS traffic silently stops and launchd sees nothing wrong.

The watchdog is a separate launchd agent (a loop under `KeepAlive`) that every `WATCHDOG_INTERVAL` seconds (`WATCHDOG_INTERVAL_BATTERY` on battery, to let the radio idle) performs a real end-to-end check:

```
curl --socks5-hostname 127.0.0.1:$SOCKS_PORT -m $WATCHDOG_TIMEOUT -fsS $WATCHDOG_URL
```

After `WATCHDOG_FAILURES` consecutive failures it runs `launchctl kickstart -k` on `tunnel-proxy`. With the defaults a half-dead tunnel is back within **~35 seconds** worst case (≤3s until the next check, three checks of ≤8s each, 3s between them, ssh reconnect); after a restart the watchdog pauses for 10s so the reconnecting tunnel is not restarted again. On battery the same sequence takes up to ~3.5 minutes.

The defaults trade recovery time for fewer false restarts, and that trade was measured. With 2 failures of 3 s, a link whose round-trip time jumped from ~6 ms to 375 ms at the first provider hop, with a few percent loss, made a working tunnel take 1–6 s for the check's TLS handshake, and the watchdog restarted it 10–74 times a day. A restart cannot help there — the new connection takes the same path — so every one of them was an outage of its own. If your link is clean and you want faster recovery, lower `WATCHDOG_TIMEOUT` in `.env`.

The check uses plain HTTP, not HTTPS, for the same reason: TLS adds one more round trip through the tunnel to every check, and on a jittery link every round trip is another chance to miss the timeout. Measured through the same tunnel, the 90th percentile was 0.76 s over HTTP against 1.55 s over HTTPS, while switching the target from Google to Cloudflare changed nothing. Plain HTTP costs no privacy here: the request travels inside ssh up to your server, and the check still exercises the whole path — SOCKS, ssh, server, internet.

gost does not need a restart: it is stateless and opens a fresh connection to the SOCKS port per request, so it picks up the new tunnel automatically. Successful checks are not logged; failures and restarts go to `~/scripts/tunnel-watchdog.log`. If `tunnel-proxy` is not loaded, the watchdog does nothing.

```bash
make install-watchdog
```

Remove it with `make uninstall-watchdog`.

## Log Size Cap

`gost` logs one line per proxied request — around 1.4 KB — and launchd writes it
to a plain file with no rotation, so the bridge log grows without bound. On one
machine it was found at **3.3 GB**, holding a line for every host visited
through the proxy.

```bash
make install-log-cap
```

A launchd agent checks the service logs every `LOG_CAP_INTERVAL` seconds
(default 300) and truncates any that passed `LOG_CAP_BYTES` (default 100 MiB).
Right before truncating it copies the last `LOG_CAP_KEEP_LINES` lines (default
2000) to `<log>.prev`, so a truncation does not leave you with an empty file at
the moment something needs diagnosing.

It truncates **in place** rather than rotating, and that is deliberate: launchd
holds these files open through `StandardOutPath` in append mode, so renaming one
would leave the service writing into the renamed file while the fresh one stayed
empty until the next restart. Truncating keeps the same inode, frees the space
immediately, and append mode makes writes resume at offset 0 instead of leaving
a sparse hole.

The trade-off is that history is discarded rather than archived. For a debug log
of proxied requests that is the point — the alternative is keeping a compressed
record of every host visited.

### The bridge itself logs only failures

`GOST_LOG_LEVEL` (default `warn`) is the other half of the fix, and the more
important one. At gost's default `info` level every proxied request costs four
log lines — one of them carrying the destination host — which measured at 125 MB
a day of ordinary use. The level cannot be lowered with a flag (`-D`/`-DD` only
raise it), so `install-http-proxy.sh` writes `~/scripts/gost-proxy.yml` and runs the
bridge with `-C`; that config is gost's own serialisation of the former flags
plus a `log` section.

At `warn` only failures remain, which measured at 7% of the volume. `warn` rather
than `error` because this binary emits no warn-level events at all — 0 out of
3231 lines sampled — so the tier costs nothing and stays available if a future
version starts using it. Note that the startup `listening on …` line is `info`
too, so it is no longer logged; `launchctl print gui/$(id -u)/gost-proxy` shows
the state instead.

## Browser Setup

Recommended: **SwitchyOmega** extension for Chrome/Firefox:

1. Create a profile with settings:
   - Protocol: `SOCKS5`
   - Server: `127.0.0.1`
   - Port: `8090`

2. In auto-switch, add rules for desired domains

## Resilience & Auto-Recovery

Both services are configured for maximum reliability via launchd.

**SSH options:**
- `ServerAliveInterval=30` — send keepalive every 30 seconds
- `ServerAliveCountMax=2` — disconnect after 2 failed keepalives (~1 min max to detect dead connection)
- `TCPKeepAlive=yes` — enable TCP-level keepalive
- `ConnectTimeout=10` — fail fast if server unreachable
- `ExitOnForwardFailure=yes` — exit if port binding fails

**launchctl options (both tunnel and gost):**
- `KeepAlive.NetworkState=true` — always restart when network is available (regardless of exit code)
- `ThrottleInterval=5` — wait 5 seconds between restart attempts

**Watchdog (optional, see above):** end-to-end check through the proxy that restarts a tunnel whose process is alive but no longer passes traffic.

## Development

CI runs [pre-commit](https://pre-commit.com) on every push and pull request: trailing whitespace, file endings, merge markers, YAML, shebangs, private keys and `shellcheck` on the scripts. Run the same checks locally with `make lint`, or once per clone install the git hook so they run on every commit:

```bash
brew install pre-commit
pre-commit install
```

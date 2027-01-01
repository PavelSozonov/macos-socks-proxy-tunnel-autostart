# Architecture & Resilience

Every piece of the stack runs as an independent `launchd` user agent and binds strictly to loopback (`127.0.0.1`). The HTTP bridge forwards through SOCKS5 rather than straight to the internet:

```text
http://127.0.0.1:8118 (gost) ──▶ socks5://127.0.0.1:8090 (ssh -D) ──▶ server ──▶ internet
```

## Watchdog

`launchd` only restarts a tunnel when the `ssh` process **exits**. After toggling a VPN or switching networks, `ssh` often stays alive while the TCP session is half-dead — SOCKS traffic silently stalls and `launchd` sees a healthy PID.

Each tunnel's watchdog is a separate `launchd` agent running a loop under `KeepAlive` (rather than `StartInterval`, which macOS coalesces to ~10 s granularity). Every `WATCHDOG_INTERVAL` seconds on AC power — or `WATCHDOG_INTERVAL_BATTERY` seconds on battery so the radio and SoC can idle — it runs a real end-to-end probe:

```bash
curl -q --max-time "$WATCHDOG_TIMEOUT" --noproxy "" \
  --socks5-hostname "127.0.0.1:$SOCKS_PORT" --fail --silent --output /dev/null -- "$WATCHDOG_URL"
```

After `WATCHDOG_FAILURES` consecutive failures (and if `WATCHDOG_FALLBACK_URL` also fails), it kickstarts the tunnel job via `launchctl kickstart -k`:

- **Worst-case recovery (defaults)**: **~30 seconds** worst-case on AC power (plugged in) on silent blackholes (≤3 s wait + three primary probes of ≤6 s each + two 3 s intervals + ≤6 s fallback probe + SSH reconnect; **~6 s** when probes fail fast on hard TCP reset), followed by a 10 s grace period when a new PID starts. On battery, idle checks run every 60 s, and as soon as a failure is detected follow-up probes switch immediately to the plugged-in cadence (`WATCHDOG_INTERVAL`).
- **Restart-storm protection (backoff & rolling rate limit)**: repeated restarts back off exponentially from `WATCHDOG_BACKOFF_INITIAL` (`30 s`) up to `WATCHDOG_BACKOFF_MAX` (`300 s`). To prevent a flapping link from resetting backoff after a single lucky probe, the cooldown and elevated backoff stay active until the tunnel remains continuously healthy for `WATCHDOG_BACKOFF_RESET` (`300 s`). As a hard upper bound during sustained link instability, a sliding-window rate limit caps restarts at `WATCHDOG_RESTART_LIMIT` (`4`) within `WATCHDOG_RESTART_WINDOW` (`900 s`, 15 min) and pauses further restarts until the oldest restart ages out of the window (set `WATCHDOG_RESTART_LIMIT=0` to disable).
- **Measured false-restart trade-off**: earlier HTTPS-only settings (`2 failures × 3 s`) on a jittery link whose first-hop RTT jumped from ~6 ms to **375 ms** with a few percent packet loss saw a working tunnel routinely take 1–6 s for a TLS handshake, causing **10–74 false restarts a day**. Restarting SSH cannot fix an upstream link — the new session traverses the same path — so every false restart created an outage of its own. Switching primary probes to plain HTTP (`p90 = 0.76 s`, well inside the `6 s` timeout), gating restarts on an independent `WATCHDOG_FALLBACK_URL` check, and using jitter-resilient AC defaults (`3 s` interval / `6 s` timeout / `3` failures) keeps real-world and multi-hop links with occasional 4–5 s latency spikes from triggering false SSH restarts, while still recovering in **~30 s** worst-case on a full hang (**~6 s** on hard reset). On severely lossy or multi-hop links, you can also tune `WATCHDOG_TIMEOUT` (e.g. `10`), `WATCHDOG_FAILURES` (e.g. `4`), `WATCHDOG_BACKOFF_*`, and `WATCHDOG_RESTART_LIMIT` per profile.
- **Why plain HTTP instead of HTTPS**: TLS adds another round trip through the tunnel on every probe, giving a jittery link another chance to miss the timeout. Measured through the same tunnel, p90 latency was **0.76 s over HTTP vs 1.55 s over HTTPS**, while switching the probe target between Google and Cloudflare made no difference. Plain HTTP costs no privacy here: the request rides encrypted inside SSH up to your server while exercising the full path (SOCKS, SSH, server, internet).
- **Secondary fallback check**: before requesting a restart, the watchdog probes an independent `WATCHDOG_FALLBACK_URL` (`https://www.cloudflare.com/cdn-cgi/trace` by default). If the secondary check succeeds, the tunnel is kept alive.
- **Stateless HTTP bridge**: `gost` opens a fresh SOCKS5 connection per request, so it recovers automatically without needing a restart.
- **Quiet by default**: successful checks are not logged; failures, restarts, and restoration times go to the profile's watchdog log. If the SOCKS listener is missing, the watchdog waits for `launchd` instead of colliding with it.

## Log Size Cap & Bridge Logging

### In-Place Truncation

At `gost`'s default verbosity, every proxied request writes ~1.4 KB of log output to a plain file via `launchd`'s `StandardOutPath` with no built-in rotation. On one machine, the bridge log grew to **3.3 GB**, recording every host visited through the proxy.

The log-cap agent runs every `LOG_CAP_INTERVAL` seconds (default `300`) and truncates any profile log exceeding `LOG_CAP_BYTES` (default `104857600` / 100 MiB). Immediately before truncating, it copies the last `LOG_CAP_KEEP_LINES` lines (default `2000`) to `<log>.prev` so you never hit an empty file while diagnosing an issue.

Truncation happens **in place** (`: > "$file"`) rather than by rename-based rotation:

- `launchd` holds `StandardOutPath` and `StandardErrorPath` open in `O_APPEND` mode.
- Renaming the file would leave the running service writing into the renamed file while a fresh file stayed empty until the next restart.
- In-place truncation preserves the inode, frees disk space immediately, and `O_APPEND` resumes writes at offset 0 without creating a sparse hole.

History is intentionally discarded rather than compressed and archived — for a proxy debug log, retaining a compressed history of every destination host is undesirable.

### Bridge Logging (`GOST_LOG_LEVEL=warn`)

Lowering `gost`'s log level is the other half of the fix. At `info`, every proxied request produces four lines — one containing the destination host — measured at **125 MB/day** of ordinary browsing. Because CLI flags (`-D`/`-DD`) only raise verbosity, each bridge renders `bridge.yml` in its profile directory and runs `gost -C`.

At `warn`, only failures are logged — measured at **7%** of `info` volume (~9 MB/day, roughly 11 days inside the 100 MiB cap). `warn` is preferred over `error` because `gost` emitted **0 warn lines out of 3,231 sampled**, so keeping the `warn` tier costs nothing while staying ready for future versions. Because the startup `listening on …` message is `info`, it is no longer printed; verify runtime status with `make status` or `launchctl print`.

## SSH Keepalive & `launchd` Options

**SSH options** (applied to `ssh -D`):

- `ServerAliveInterval=30` — send keepalive probe every 30 s.
- `ServerAliveCountMax=2` — exit after 2 missed keepalives (~1 min max to detect a dead peer).
- `TCPKeepAlive=yes` — enable TCP-level keepalive.
- `ConnectTimeout=10` — fail fast when the server is unreachable.
- `ExitOnForwardFailure=yes` — exit immediately if the local port cannot be bound.
- `ConnectionAttempts=1`, `BatchMode=yes`, `IdentitiesOnly=yes`, `StrictHostKeyChecking=yes` — never prompt interactively or accept unverified keys.

**`launchd` options** (tunnel, bridge, and watchdog):

- `KeepAlive=true` — restart automatically regardless of exit code.
- `RunAtLoad=true` — start automatically on login.
- `ThrottleInterval=5` — wait 5 seconds between restart attempts.

## Direct `launchctl` Commands

Every component is a standard GUI `launchd` agent in domain `gui/$(id -u)` with label `<LABEL_PREFIX>.<kind>.<name>` (default prefix `macos-tunnel`, plus `.watchdog` and `.log-cap` suffixes). Plists live in `~/Library/LaunchAgents/` and runtime files/logs live in `~/Library/Application Support/macos-tunnel/<kind>/<name>/`.

| Action | Command |
|--------|---------|
| Status | `launchctl print gui/$(id -u)/<label>` |
| Restart | `launchctl kickstart -k gui/$(id -u)/<label>` |
| Stop | `launchctl kill TERM gui/$(id -u)/<label>` |
| Logs | `tail -f "$HOME/Library/Application Support/macos-tunnel/<kind>/<name>/<label>.log"` |

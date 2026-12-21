# Troubleshooting

## `gost` Crashes on Apple M5 Pro / M5 Max

`gost` 3.3.0 from Homebrew (current as of September 2026) crashes at startup on Macs with an Apple M5 Pro or M5 Max chip. Its `go-m1cpu` 0.1.6 dependency reads an IOKit CPU-frequency property that these chips do not expose and dereferences the missing value during package `init` — before any flag or config file is parsed:

```text
SIGSEGV: segmentation violation
signal arrived during cgo execution
github.com/shoenig/go-m1cpu._Cfunc_initialize()
```

A base M5 still exposes the property, so the same binary works there. `brew reinstall gost` does not help because the bottle is identical. The upstream fix (`go-m1cpu` 0.2.1) is included in `gost` nightly builds since 2026-09-13.

`make setup` and `make install-http-proxy` run `gost -V` before making any changes and abort cleanly if it crashes. To fix it, replace the Homebrew binary with a nightly build:

```bash
brew uninstall gost
cd ~/Downloads
curl -sSLO https://github.com/go-gost/gost/releases/download/v3.3.1-nightly.20260922/gost_3.3.1-nightly.20260922_darwin_arm64.tar.gz
tar xzf gost_3.3.1-nightly.20260922_darwin_arm64.tar.gz gost
mv gost /opt/homebrew/bin/gost
/opt/homebrew/bin/gost -V      # must print the version, not crash
```

Then install or restart the HTTP bridge profile:

```bash
make install-http-proxy BRIDGE=http-<name> CONFIG=~/.config/macos-tunnel/<name>.conf
# or if already installed:
make restart BRIDGE=http-<name>
```

Newer nightlies are on the [gost releases page](https://github.com/go-gost/gost/releases) (`darwin_arm64` archive). Homebrew ignores binaries it did not install, so `brew upgrade` leaves it intact. Once Homebrew ships a release newer than `3.3.0`, switch back with:

```bash
rm /opt/homebrew/bin/gost && brew install gost
```

## `gost: not found` After Migration Assistant

Migration Assistant copies your home directory (`~/Library/LaunchAgents`, `~/Library/Application Support/macos-tunnel`, `~/.config/macos-tunnel`, `~/.ssh`), so SOCKS tunnels and watchdogs start automatically on the new Mac. However, Homebrew binaries outside `$HOME` are **not** migrated, leaving the HTTP bridge port refusing connections with `gost: not found` in the bridge log.

Reinstall `gost` and restart each HTTP bridge profile (which also refreshes the binary path when moving from Intel `/usr/local/bin` to Apple Silicon `/opt/homebrew/bin`):

```bash
brew install gost
make restart BRIDGE=http-<name>
make status
```

Do not bind another proxy (such as Privoxy) on the HTTP bridge port — it conflicts with `gost` and, with its default config, forwards traffic directly to the internet instead of through the SSH tunnel.

## Removing Legacy Single-Tunnel LaunchAgents

If you previously used the legacy `.env` single-tunnel setup before upgrading to named profiles, unload and remove the old unnamed services so their ports do not collide:

```bash
for s in tunnel-proxy gost-proxy tunnel-watchdog log-cap; do
  launchctl bootout "gui/$(id -u)/$s" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$s.plist"
done
```

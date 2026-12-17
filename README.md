# nixpm

A tiny, friendly package-manager wrapper around [Nix](https://nixos.org/). Inspired by `pacman` and Homebrew, it gives you simple commands for everyday Nix operations — plus optional desktop-menu integration so newly-installed GUI apps show up right away instead of after a logout.

---

## Features

- **`search`**, **`install`**, **`remove`**, **`list`** — the basics, done cleanly
- **`info`** — one-line metadata (description, homepage, license, main program)
- **`upgrade`** — refreshes the package index first, then upgrades everything (like `pacman -Syu`); on the v2 backend it shows live progress and a heartbeat while nix builds
- **`apps`** — see which installed Nix packages ship `.desktop` files
- **`update` upgrade preview** — after refreshing channels, optionally shows exactly which installed packages can be upgraded using each backend's own dry run — on v2 `nix profile upgrade --all --dry-run`, on v1 `nix-env -u --dry-run` — so it uses nix's own version logic
- **`generations`/`prune`** — inspect profile generations and how much disk each pins; prune old ones and GC
- **Auto desktop reload** — detects Omarchy, Hyprland, Sway, or KDE Plasma and reloads the launcher/menu after install/remove
- **Pure Bash** — no Python, no compiled code, one small script
- **Works everywhere Nix works** — Arch, NixOS, macOS, WSL, you name it

---

## Install

### Quick (curl)

> ⚠️ Hosted at `strtPath/nixpm`.

```bash
curl -fsSL https://raw.githubusercontent.com/strtPath/nixpm/main/scripts/install.sh | bash
```

`main` carries the current installer; the script resolves the newest published release and checksum-verifies the nixpm it installs.

### First time on plain Linux (not NixOS)

Nix itself needs `/nix` to exist before its installer will run unattended:

```bash
sudo mkdir -m 0755 /nix && sudo chown "$USER" /nix
```

(Installing Nix via its interactive installer does this for you. Skip this
section if Nix already works on your machine.)

### Manual

```bash
git clone https://github.com/strtPath/nixpm.git
cd nixpm
make install        # copies to ~/.local/bin
```

Or just copy `bin/nixpm` anywhere on your `PATH` and `chmod +x` it.

---

## Usage

```bash
# Search
nixpm search firefox

# Install (reloads your desktop launcher/menu automatically on supported DEs)
nixpm install firefox

# Remove
nixpm remove firefox

# List installed packages
nixpm list

# Which ones have menu entries?
nixpm apps

# Show package metadata
nixpm info pavucontrol

# Enter a temporary shell with the package available
nixpm shell go

# Update nix channels / flake inputs; prompts to preview available upgrades
nixpm update

# Upgrade everything (refreshes the package index first, like pacman -Syu);
# on the v2 backend: live progress + a heartbeat while nix builds, then what changed
nixpm upgrade

# See how much disk each profile generation pins
nixpm generations

# Remove past generations — asks how many to remove (starting with the oldest, so
# recent generations stay rollback-able), shows what was removed, then offers GC
nixpm prune

# Non-interactive: remove the 3 oldest generations; --gc reclaims right away
nixpm prune 3 --gc
```

### A note on upgrade time

On the v2 backend, Nix downloads prebuilt binaries when a cache has them and
builds the rest locally; many installed packages may be rebuilt after a
snapshot refresh even when their versions do not change, so a multi-package
upgrade can run for many minutes — especially on a machine with several
packages installed. While it works, `nixpm upgrade` prints a periodic
`upgrading... Ns` heartbeat on stderr so a long run still looks alive; the
`==> Upgrades applied:` summary at the end summarises what changed (version
bumps are listed; same-version rebuilds are counted).

### Global flags

| Flag | Effect |
|------|--------|
| `--no-restart` | Skip the automatic desktop-menu reload after install/remove/upgrade |
| `-h`, `--help` | Show help |
| `-V`, `--version` | Show version |

---

## Desktop integration (optional)

### The problem

Nix installs packages to `/nix/store/…` and symlinks them into `~/.nix-profile/`. Most desktop environments and launchers search for `.desktop` files using the `XDG_DATA_DIRS` environment variable. By default this **does not include** `~/.nix-profile/share`, so GUI apps installed via Nix may not appear in your app menu until you log out and back in.

### What nixpm does

After `install`, `remove`, or `upgrade`, `nixpm` attempts to reload your session so launchers notice the change:

| Desktop / WM | Action |
|-------------|--------|
| **Omarchy** (Hyprland + Quickshell) | `omarchy restart shell` |
| **Hyprland** (plain) | `hyprctl reload` + hint to restart launcher |
| **Sway** | `swaymsg reload` |
| **KDE Plasma** | `kbuildsycoca6` (rebuilds app database) |
| **Other / none** | Prints a notice to log out or restart your launcher |

You can disable this entirely:

```bash
nixpm --no-restart install firefox
```

Or in your config (see below).

### Persistent fix for Hyprland / Sway

If you want Nix apps to be visible **permanently** without needing to reload every time, add the Nix profile paths to your compositor's startup environment.

**`~/.config/hypr/envs.lua`** (or equivalent):
```lua
local xdg = os.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
if not xdg:find("/.nix-profile/share", 1, true) then
  xdg = xdg .. ":" .. os.getenv("HOME") .. "/.nix-profile/share:/nix/var/nix/profiles/default/share"
end
hl.env("XDG_DATA_DIRS", xdg)

local path = os.getenv("PATH") or "/usr/local/bin:/usr/bin"
if not path:find("/.nix-profile/bin", 1, true) then
  path = os.getenv("HOME") .. "/.nix-profile/bin:/nix/var/nix/profiles/default/bin:" .. path
end
hl.env("PATH", path)
```

Then in `~/.config/hypr/hyprland.lua`:
```lua
require("hypr.envs")
```

Also create `~/.config/environment.d/90-nix.conf` for systemd user services:
```ini
XDG_DATA_DIRS=/usr/local/share:/usr/share:/home/YOURNAME/.nix-profile/share:/nix/var/nix/profiles/default/share
```

For **Sway**, add to your `~/.config/sway/config`:
```sway
set $nix_datadir $HOME/.nix-profile/share:/nix/var/nix/profiles/default/share
set $nix_bindir $HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin

exec systemctl --user set-environment XDG_DATA_DIRS=$XDG_DATA_DIRS:$nix_datadir
exec systemctl --user set-environment PATH=$nix_bindir:$PATH
```

---

## Configuration

Create `~/.config/nixpm/config` (bash-sourced, optional):

```bash
# Which nixpkgs to use: on v1 an attribute path or channel name,
# on v2 an indirect flake ref (`nixpkgs` or `nixpkgs/<branch>`)
NIXPM_NIXPKGS="nixpkgs"

# Auto-reload desktop session after install/remove/upgrade
#   true  = always try (warn if unsupported)
#   auto  = only if a supported DE/WM is detected (default)
#   false = never try
NIXPM_RESTART_MENU="auto"

# Allow unfree packages for install/upgrade on the v2 backend
#   true|1|yes      = run those nix calls with NIXPKGS_ALLOW_UNFREE=1 --impure
#   false|no|0|off  = leave nix's licence policy alone (default)
# --impure also makes those four calls read ~/.config/nixpkgs/config.nix again.
NIXPM_ALLOW_UNFREE="false"

# --- Search speed (optional) ---
# nixpm speeds up `search` by grepping a local index instead of asking nix to
# re-evaluate the whole of nixpkgs every time (the same trick pacman uses with
# its sync database). The index is built on the first `search` and rebuilt
# lazily when it goes stale (after the TTL, or after a channel refresh) — not
# eagerly on every `update`, which is why `update` stays fast.
NIXPM_SEARCH_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/nixpm"  # where the index lives
NIXPM_SEARCH_TTL=86400                                          # rebuild after 24h (seconds)
NIXPM_SEARCH_WORKERS=4                                          # eval workers for a cold index build
```

---

## Storage & eviction

nixpm's own cache is small and flat: the local search index
(`~/.cache/nixpm/<source>-search`, ~10 MB per package source) is replaced
in place on rebuild, so it does not grow over time.

The big disk user is Nix itself. Every `nixpm update` (and every `upgrade`,
which refreshes first) downloads a fresh nixpkgs snapshot — hundreds of MB
— into `/nix/store`, and each profile generation keeps its snapshot and its
packages alive.

See what's holding space and trim it:

```bash
nixpm generations        # list generations + how much disk each pins
nixpm prune              # interactively remove the oldest generations (keeps the current)
nixpm prune 3            # remove the 3 oldest generations
nixpm prune --gc         # prune, then reclaim with nix-store --gc (asks first when interactive)
nix-store --gc           # actually reclaim the freed disk space
```

`nixpm prune` only drops the generation links; run `nix-store --gc` to
reclaim the space — or let `nixpm prune --gc` do both, prompting first.
(Nix may also collect garbage automatically over time.)

If you interrupt a cold search-index build, a temporary file may be left in
`NIXPM_SEARCH_CACHE_DIR` — safe to delete.

---

## Requirements

- [Nix](https://nixos.org/download/) package manager (multi-user mode recommended)
- Bash 4.0+
- `jq` — required by the v2 (`nix profile`) backend for the verbs that read the
  profile (`list`, `apps`, `list-derivations`, `install`, `remove`, `upgrade`)
  and the update preview; nixpm uses v2 when your profile was created or
  converted by `nix profile`, or when no profile link is recognised on Nix
  2.15+. jq is optional on the v1 (`nix-env`) backend, where it only
  pretty-prints `info` output. On v2, install it with
  `nix profile install nixpkgs#jq`.

---

## Why not just use `nix-env`?

You absolutely can — `nixpm` is just a thin wrapper that:

1. Saves you typing `nix-env -iA nixpkgs.` prefixes
2. Formats `nix search` output so it's readable
3. Speeds up `search` by grepping a local index instead of re-evaluating nixpkgs each time
4. Restarts your desktop environment automatically so new apps appear
5. Provides familiar, short aliases (`search`, `install`, `remove`, `list`)

If you prefer the raw Nix CLI, keep using it. `nixpm` is for people who want the Nix ecosystem without memorizing `nix-env` flags.

---

## License

MIT

# Changelog

## v0.4.4

- `upgrade` on the v2 backend shows live progress while nix works instead of
  leaving the `==> Upgrading all installed packages...` header on screen until
  the summary. It streams a filtered view of nix's stderr: each flake-sourced
  upgrade as nix resolves it (`Upgrading age...`), the build and fetch phase
  headers, `building <name>` lines, fetch progress every 100 paths plus a
  final `fetched <count>/<total> paths...` completion line once nix has
  announced a fetch total, and an `upgrading... <n>s` heartbeat every 10
  seconds by default. Progress and the heartbeat go to stderr, while the
  header and summary stay on stdout so a redirected run still records only
  what changed. Targeted upgrades show the same view without a duplicate
  package line, and the `update` preview stays summary-only.
- `install` and `remove` on the v2 backend print a per-package confirmation
  line on success (`==> Installed <pkg>.` / `==> Removed <pkg>.`), matching
  the v1 wording (issue #53).
- README and `nixpm --help` explain that Nix builds uncached packages locally,
  so a multi-package upgrade after a snapshot refresh can take many minutes
  even when no version changes, and that the heartbeat shows the command is
  still working (issue #50).

## v0.4.3

- No-argument verbs refuse stray positional arguments instead of ignoring them:
  `nixpm update age` exits 1 with the usage line and points at
  `nixpm upgrade age`; the same guard covers `list`, `list-derivations`,
  `apps`, `generations`, `version`, `restart-menu` and the leading
  `--version`/`-V` flags (issues #38, #39).
- `update` on the v2 backend warns separately about every registry entry it
  replaces — the exact ref and the base `nixpkgs` entry — and the pin-failure
  message says "the registry file was restored (no pin was written)" when no
  previous pin existed (issue #28).
- README: `jq` is documented as required by the v2 backend
  (`nix profile install nixpkgs#jq`), and the upgrade-preview and
  `NIXPM_NIXPKGS` notes are backend-qualified (issues #34, #35).

## v0.4.2

- The v2 upgrade preview and summary show package versions instead of nixpkgs
  revs: `age: 1.3.2 -> 1.4.0`. Packages that are rebuilt at the same version
  collapse into one `N package(s) rebuilt with no version change.` line, so a
  snapshot refresh no longer buries the rows that actually moved (issue #29).
- The version row falls back to the rev row whenever the eval fails or nix
  prints a line nixpm cannot parse, and the run says how many lines it could
  not summarise instead of guessing.

## v0.4.1

- `update` on the v2 backend now actually advances the nixpkgs pin. On nix
  2.36, `nix registry pin` against an entry that was already a locked tarball
  was a silent no-op: it rewrote the same snapshot and exited 0. nixpm clears
  the user entry first (keeping a full-registry backup and restoring it if the
  refresh fails), so the indirect ref resolves again. A locked base `nixpkgs`
  is cleared too when pinning `nixpkgs/<branch>` (issue #26).
- `update` exits nonzero when the refresh fails. It used to return 0 and offer
  an upgrade preview against the old snapshot.
- `update` warns before replacing a pin that is not a NixOS channel snapshot
  (a fork or a `path:` checkout), since a successful refresh commits the
  registry to the channel.
- `generations` labels the channels profile as legacy on the v2 backend, which
  never updates it.

## v0.4.0

nixpm learned to read and write the modern `nix profile` backend, so it
keeps working on machines where `nix-env` and `nix-channel` are deprecated
(issue #13).

- The backend is picked once per run from what `$XDG_STATE_HOME/nix/profiles/profile`
  actually resolves to: a `*-user-environment` store path means nix-env,
  a `*-profile` store path means nix profile. Only a machine with no
  profile link at all falls back to asking `nix --version`.
- `install`, `remove`, `list`, `list-derivations`, `upgrade`, `update`,
  `apps` and `info` all dispatch per backend. On v2 the verbs speak
  `nix profile`, and nothing anywhere calls `nix-env` or `nix-channel`.
- `update` on v2 pins nixpkgs through `nix registry pin` (a locked flake
  tarball), with one automatic remove-and-repin if the registry holds a
  stale locked entry. A channel name in `NIXPM_NIXPKGS` now fails up
  front on v2 with a message naming the fix.
- `info` on v2 treats the flake registry as the only source of truth:
  no channel-import fallback, no `nix-env -qaA` last resort.
- `upgrade`/`update` no longer die silently on v2 when the dry run finds
  nothing to do (or fails): the summary renderer survives an empty
  input, a failed nix call now warns with its exit code, and a full run
  that found nothing says so — but only when every installed element is
  flake-sourced, because nix skipped the rest (issue #16).
- `list` and `apps` print the name you know a package by
  (`kdePackages.filelight`, `python313Packages.vllm`) instead of the raw
  attribute path, sorted by that name with the columns measured against the
  longest one. Elements that only have a numeric profile index show `?`, and
  `apps` lists one line per launcher — no more 5-entry cap — naming the
  owning package when two desktop ids share a short name (issue #18).
- Profiles holding an unfree package no longer wedge `update`/`upgrade`:
  `NIXPM_ALLOW_UNFREE=true` (or `1`/`yes`) runs the four instantiating nix
  calls with `NIXPKGS_ALLOW_UNFREE=1 … --impure`, which keeps the nixpkgs
  pin intact but lets nix's licence assert pass (issue #17). A failed
  upgrade now prints the tail block of nix's stderr — anchored on its last
  `error:` line, capped at 12 lines — instead of discarding it, and when
  the failure is the unfree assert it names the knob and the config file.

## v0.3.1

Small machines can no longer be bricked by nixpm's own good intentions.

- `search` builds a local index once and greps that for later queries.
  On machines under ~6 GB the first whole-package-set evaluation is
  refused up front (exit 3) with a pointer to `nixpm install <name>`,
  instead of freezing the box. Tune with `NIXPM_MIN_INDEX_MEM_MB`
  (0 disables the guard); cgroup limits are honoured, so containers
  are judged by their own memory cap.
- `upgrade` with no arguments scans the whole package set — same guard,
  same exit code. `upgrade <name>` still runs ungated.
- Search queries are matched literally: `nixpm search 'lib(foo'` no
  longer crashes awk, and `a.b` no longer matches `aXb`.
- `nixpm help`, `--version` and a clean no-nix error now work on a
  machine without Nix — two readable lines pointing at nixos.org,
  no raw `\n`.
- Unknown commands are caught by nixpm before Nix gets a chance to
  complain about them.
- `--no-restart` is accepted before or after the subcommand and can no
  longer be mistaken for a package name.
- `apps` finds `.desktop` files in any output of multi-output packages
  (geany and friends).
- `install.sh` no longer aborts when Nix is missing; nixpm's own
  preflight reports that at first use instead.
- Long index builds print a heartbeat every 10 seconds so you know
  nothing has hung.
- A low-RAM machine that already has an index keeps searching it (with
  a staleness warning) instead of being locked out of `search` entirely.
- `search --rebuild` forces a fresh index when you want one.
- `install.sh` pins its download to HTTPS (a downgrade on a flaky
  network is a MITM vector for a script that runs as you).
- nixpm now says so at startup if it meets bash 3 (macOS default),
  rather than dying inside `mapfile`.

One caveat about the memory guard: it protects the **cold-cache** case.
A machine whose `~/.cache/nix` is already warm can finish the same
whole-package-set eval in seconds — the guard cannot tell the two
apart and refuses anyway. Anyone verifying guard behaviour on a small
machine must start from an empty eval cache, or the run certifies
nothing.

## v0.3.0

Initial single-file CLI: pacman-flavoured commands, local search index,
upgrade preview, desktop-menu reload. Earlier history lives in the git log.

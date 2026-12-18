# Install confirmation spec — v2 `install` (and `remove`) success lines

Status: DRAFT rev 1 — operator ruled D1=(b) and D2=(a) on 2026-12-18; awaiting senior sign-off.

Base: dev @ `cf36fdb0cb80f8ab0764ef7bdcaa55213aed3ed7` (PR #51 docs-only moved dev from 339d236; line citations below were first verified at 339d236 and re-checked here — install/tests line numbers unchanged; issue #53).

## Context (live probes)

- v2 `install` path: `_install_v2` (bin/nixpm:1045–1063) prints `out "Installing ${pkg}..."` (1058), runs `_nix_x_unfree profile install "${NIXPM_NIXPKGS}#${pkg}"` (1059), dies on failure (1060), and the loop ends with no success line. `cmd_install`'s v2 branch (1445–1449) then calls `_post_install_reload` (1448). Observed live after an install: `==> Installing <pkg>...`, nix's stderr output, then `==> Restarting Omarchy shell...` / `==> Omarchy shell restarted.` — no installed line. On Nix 2.36.1 the visible stderr output can be the deprecated `profile install` warning (tracked separately in issue #52), which makes the missing confirmation more obvious.
- v1 parity: `cmd_install`'s v1 loop prints `out "Installing ${C_B}${pkg}${C_RST} from ${NIXPM_NIXPKGS}..."` (1452), runs `nix-env -iA` (1453), then `ok "Installed ${pkg}."` (1454). `cmd_remove` v1 prints `ok "Removed ${pkg}."` (1469).
- v2 `remove` path has the same gap: `_remove_v2` (1065–1088) prints `out "Removing ${pkg}..."` (1079), runs `_nix_x profile remove "$key"` (1080), dies on failure (1081), prints the path-element GC hint when the key is a path (1083–1086), and ends with no success line.
- Tests: the v2 install row (`tests/run.sh:731–735`) asserts rc, the `profile install` log call and no v1 calls; the v2 remove row (763–767) asserts rc/key/no v1 calls; unfree install rows (1041–1053, 1596–1628) assert warnings and exact argv. None assert a success line; none have a shim failure hook for `profile install`/`profile remove` (the shim only special-cases `profile upgrade`, tests/run.sh:114–127, and everything else falls through to `exit 0` at 127).

## Requirements

Operator-ruled 2026-12-18: D1=(b) v2 `install` + `remove`; D2=(a) v1 parity wording/placement.

### R1 — v2 install prints one success line per package

Change: in `_install_v2`, after the nix call succeeds (after the `if ! _nix_x_unfree profile install ...` failure block, 1059–1061), print `ok "Installed ${pkg}."` — the same wording/shape v1 uses (1454) and to stdout via `ok()` (green `==>`). Placement: before the next package's `Installing ...` header or the post-loop `_post_install_reload` output.

Acceptance:
- Single v2 install (shim rc 0): output contains `==> Installing hello...` and `==> Installed hello.`; `Installed hello.` appears after `Installing hello...`; rc 0; `profile install` still logged; no nix-env call.
- Multi-package v2 install `hello neovim`: rows in order `Installing hello...`, `Installed hello.`, `Installing neovim...`, `Installed neovim.` (one confirmation per package).
- Nix failure (new shim knob, R5): rc 1, existing `Install failed for 'hello'. ...` die message present, no `Installed hello.` line.
- Nix stderr output during a successful install (e.g. a warning line) still precedes the `Installed <pkg>.` line.

### R2 — v2 remove parity

Change: in `_remove_v2`, after the nix remove succeeds (after 1080–1082), print `ok "Removed ${pkg}."` (v1 parity, 1469), before the path-element GC hint (1083–1086) and before the next package.

Acceptance:
- v2 remove hello (shim rc 0): output contains `==> Removing hello...` then `==> Removed hello.`; rc 0; `profile remove` still logged; no nix-env call.
- Remove failure (new shim knob): rc 1, existing `Remove failed for 'hello'.` die message, no `Removed hello.` line.
- Path-element remove key starting `/`: `Removed <pkg>.` precedes the existing `Run 'nix-store --gc' to reclaim disk space.` info line.
- Multi-package v2 remove `hello neovim`: one `Removed <pkg>.` per package in order.

### R3 — unchanged surfaces

- v1 `cmd_install`/`cmd_remove` output and behavior unchanged (1451–1455, 1466–1470); `ok "Installed ${pkg}."`/`ok "Removed ${pkg}."` stay as they are.
- Failure die messages and rc unchanged; `_post_install_reload` placement unchanged (after all packages, v2 install 1448 / v2 remove 1463).
- Nix command shapes unchanged (`profile install`/`profile remove`; issue #52 is a separate follow-up).
- Help/README unchanged (no new flags or behavior contracts).

### R4 — tests and harness

- Shim: add failure hooks for the two subcommands before the fall-through `exit 0` (tests/run.sh:114–127), e.g. `NIXPM_TEST_INSTALL_FAIL` when `$*` matches `*profile install*` (echo a simulated error to stderr, `exit "$NIXPM_TEST_INSTALL_FAIL"`) and `NIXPM_TEST_REMOVE_FAIL` for `*profile remove*`. Keep the `profile upgrade` branch untouched.
- New rows: R1/R2 acceptance bullets above, asserting the exact `==> Installed <pkg>.` / `==> Removed <pkg>.` text (ok() prefix) and order, success and failure for both verbs, multi-package ordering, and the path-element GC-hint ordering.
- Existing rows stay green: v2 install 731–735, v2 remove 763–767, unfree rows 1041–1053 and 1596–1628, no-jq rows 758–759; suite + shellcheck clean. Report measured suite count (baseline at 339d236: 708 pass / 0 fail).

## Decisions (operator, 2026-12-18)

- **D1 — scope. RULED: (b)** — v2 `install` + `remove`. `_remove_v2` has the same missing-success-line gap as `_install_v2`; v1 prints both `Installed ${pkg}.` and `Removed ${pkg}.`; fixing both gives v2 parity in one change with the same risk as (a). Rejected: (a) install only.
- **D2 — wording/placement. RULED: (a)** — exact v1 parity: `ok "Installed ${pkg}."` / `ok "Removed ${pkg}."` after each successful per-package nix call, before the next package or reload/path hint. Rejected: alternative wording/version line.

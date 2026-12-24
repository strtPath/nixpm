# Install confirmation spec — v2 `install` (and `remove`) success lines

Status: SIGNED OFF — senior round-2 GO 9/10 at rev 2, 2026-12-19
(~/.hermes/reviews/nixpm-install-confirm-card-seniordev-verdict-r2.txt). Operator ruled D1=(b) and
D2=(a) on 2026-12-18; rev 2 folds the senior round-1 NO-GO 7/10 minimum fix list
(~/.hermes/reviews/nixpm-install-confirm-card-seniordev-verdict-r1.txt; H1–H2, M1–M4, N1–N4): exact
shim hooks and `NIXPM_TEST_PROFILE_STDERR` fixture, line-exact/count/stdout assertions, corrected
anchors and wording, no-match/ambiguous/path-element rows. Implemented in #55.

Base: dev @ `cf36fdb0cb80f8ab0764ef7bdcaa55213aed3ed7` (PR #51 moved dev from 339d236 with
docs/help text only; install/tests anchors unchanged; issue #53).

## Context (code probes; operator report labelled)

- v2 `install` path: `_install_v2` (bin/nixpm:1045–1063) prints `out "Installing ${pkg}..."` (1058), runs `_nix_x_unfree profile install "${NIXPM_NIXPKGS}#${pkg}"` (1059), dies on failure (1060), and the loop ends with no success line. `cmd_install`'s v2 branch (1445–1449) then calls `_post_install_reload` (1448). Operator-reported live output after an install (ASSUMED, not re-run by the parent): `==> Installing <pkg>...`, nix's stderr output, then `==> Restarting Omarchy shell...` / `==> Omarchy shell restarted.` — no installed line. On Nix 2.36.1 the visible stderr output can be the deprecated `profile install` warning (tracked separately in issue #52), which makes the missing confirmation more obvious.
- v1 parity: `cmd_install`'s v1 loop prints `out "Installing ${C_B}${pkg}${C_RST} from ${NIXPM_NIXPKGS}..."` (1452), runs `nix-env -iA` (1453), then `ok "Installed ${pkg}."` (1454). `cmd_remove` v1 prints `ok "Removed ${pkg}."` (1469).
- v2 `remove` path has the same gap: `_remove_v2` (1065–1089) prints `out "Removing ${pkg}..."` (1079), runs `_nix_x profile remove "$key"` (1080), dies on failure (1081), prints the path-element GC hint when the key is a path (1083–1086), and ends with no success line.
- Tests: the v2 install row (`tests/run.sh:731–735`) asserts rc, the `profile install` log call and no v1 calls; the v2 remove row (763–767) asserts rc/key/no v1 calls; unfree install rows (1041–1053, 1596–1628) assert warnings and exact argv. None assert a success line; none have a shim failure hook for `profile install`/`profile remove`. For profile subcommands the shim only special-cases `profile upgrade` (tests/run.sh:114–125); the search branch is at 126 and everything else falls through to `exit 0` at 127.

## Requirements

Operator-ruled 2026-12-18: D1=(b) v2 `install` + `remove`; D2=(a) v1 parity wording/placement.

### R1 — v2 install prints one success line per package

Change: insert exactly one line `    ok "Installed ${pkg}."` in `_install_v2` between bin/nixpm:1061 (`fi`) and 1062 (`done`) — after the `if ! _nix_x_unfree profile install ...` failure block succeeds, before the next loop iteration/reload. No other line moves. It uses the loop variable `pkg`, stdout via `ok()` (`==> Installed <pkg>.`, period, no ellipsis), per package including package 1 when a later package fails.

Acceptance:
- Single v2 install of `hello` (shim rc 0), stdout captured separately: rc 0; stdout contains the line exactly equal to `==> Installed hello.` exactly once (line-exact match, e.g. `grep -qxF '==> Installed hello.'` or awk `$0 == "==> Installed hello."`); stderr has no success line; `Installing hello...` earlier line number than `Installed hello.`; `profile install` still logged; no nix-env/nix-channel call.
- Multi-package v2 install `hello neovim`: strict increasing line numbers `Installing hello...` < `Installed hello.` < `Installing neovim...` < `Installed neovim.`; exactly two lines matching `^==> Installed `; one confirmation per package.
- Nix failure (`NIXPM_TEST_INSTALL_FAIL=1`, R4): rc 1, existing `Install failed for 'hello'.` die message present, zero lines equal to `==> Installed hello.`; `profile install` call logged.
- Success-path stderr order (`NIXPM_TEST_PROFILE_STDERR='warning: simulated nix warning'`, R4): rc 0; the warning line appears on stderr and its line number strictly precedes the `==> Installed hello.` line (combined capture for ordering); the failure row above also kills any implementation that prints the success line before the nix call.

### R2 — v2 remove parity

Change: insert exactly one line `    ok "Removed ${pkg}."` in `_remove_v2` between bin/nixpm:1082 (`fi`) and 1083 (`if [[ "$key" == /* ]]`) — after `_nix_x profile remove "$key"` succeeds, before the path-element GC hint and before the next package. It uses `pkg` (the CLI argument), never `key`.

Acceptance:
- Single v2 remove of `hello` (shim rc 0), stdout captured separately: rc 0; stdout contains the line exactly equal to `==> Removed hello.` exactly once (line-exact match); stderr has no success line; `Removing hello...` earlier line number than `Removed hello.`; `profile remove` still logged; no nix-env/nix-channel call.
- Multi-package v2 remove `hello neovim`: strict order `Removing hello...` < `Removed hello.` < `Removing neovim...` < `Removed neovim.`; exactly two lines matching `^==> Removed `.
- Remove failure (`NIXPM_TEST_REMOVE_FAIL=1`, R4): rc 1, existing `Remove failed for 'hello'.` die message present, zero lines equal to `==> Removed hello.`; `profile remove` call logged.
- Path-element remove: fixture element key starts `/` (e.g. `/nix/store/...`, with `name` matching the CLI arg or invoked by the exact path key), profile-list fixture as the existing schema allows; rc 0; `==> Removed <pkg>.` line number strictly precedes the exact info line `  Run 'nix-store --gc' to reclaim disk space.` (two-space `info` prefix); `profile remove <path key>` logged.
- No-match and ambiguous-match remove rows: no-match `hello` (absent from fixture) rc 1 + existing `No installed element matches 'hello'.` message + zero `==> Removed hello.` lines; ambiguous fixture with two elements matching `hello` rc 1 + existing `'hello' matches several installed elements:` / `Remove by the exact element key` lines + zero success lines.

### R3 — unchanged surfaces

- v1 `cmd_install`/`cmd_remove` output and behavior unchanged (1451–1455, 1466–1470); `ok "Installed ${pkg}."`/`ok "Removed ${pkg}."` stay as they are.
- Failure die messages and rc unchanged; `_post_install_reload` placement unchanged (after all packages, v2 install 1448 / v2 remove 1463).
- Nix command shapes unchanged (`profile install`/`profile remove`; issue #52 is a separate follow-up).
- Help/README unchanged (no new flags or behavior contracts).

### R4 — tests and harness

- Shim placement: add the hooks immediately after the `profile upgrade` branch's closing `fi` (tests/run.sh:125), before the search fall-through loop at 126. Exact branches (tests/run.sh generates the shim via an unquoted heredoc, hence the `\$` escapes in test source):
```bash
if [[ -n "\${NIXPM_TEST_INSTALL_FAIL:-}" && "\$*" == *"profile install"* ]]; then
  echo "error: simulated profile install failure" >&2
  exit "\$NIXPM_TEST_INSTALL_FAIL"
fi
if [[ -n "\${NIXPM_TEST_REMOVE_FAIL:-}" && "\$*" == *"profile remove"* ]]; then
  echo "error: simulated profile remove failure" >&2
  exit "\$NIXPM_TEST_REMOVE_FAIL"
fi
if [[ -n "\${NIXPM_TEST_PROFILE_STDERR:-}" && ( "\$*" == *"profile install"* || "\$*" == *"profile remove"* ) ]]; then
  echo "\$NIXPM_TEST_PROFILE_STDERR" >&2
fi
```
  Tests set the failure knobs to `1`; failure rows assert rc 1, the existing die substring (`Install failed for 'hello'.` / `Remove failed for 'hello'.`), zero lines equal to the success line, and the profile call logged. `NIXPM_TEST_PROFILE_STDERR` is the shared success-path stderr fixture for R1's stderr-order row.
- Assertions: line-exact matching only (`grep -qxF '==> Installed hello.'` / awk `$0 == "==> Installed hello."`; same for `Removed`). Single-package rows capture stdout separately (or assert the success line is absent from stderr). Multi-package rows assert strict increasing line numbers and exactly two `^==> Installed ` / `^==> Removed ` lines. Failure rows assert zero lines equal to the success line.
- Rows required: all R1/R2 acceptance bullets above — single success + stdout-only, multi strict order + counts, failure for both verbs, stderr-order fixture, path-element key/GC-hint ordering, no-match and ambiguous-match remove rows. Keep the `profile upgrade` shim branch untouched.
- Existing rows stay green: v2 install 731–735, v2 remove 763–767, unfree rows 1041–1053 and 1596–1628, no-jq rows 758–759; suite + shellcheck clean. Report measured suite count (baseline at cf36fdb: 708 pass / 0 fail).

## Decisions (operator, 2026-12-18)

- **D1 — scope. RULED: (b)** — v2 `install` + `remove`. `_remove_v2` has the same missing-success-line gap as `_install_v2`; v1 prints both `Installed ${pkg}.` and `Removed ${pkg}.`; fixing both gives v2 parity in one change with the same risk as (a). Rejected: (a) install only.
- **D2 — wording/placement. RULED: (a)** — exact v1 parity: `ok "Installed ${pkg}."` / `ok "Removed ${pkg}."` after each successful per-package nix call, before the next package or reload/path hint. Mirrors only the `ok` lines: v2's plain `Installing/Removing ${pkg}...` headers stay as they are, and v1's colored `Installing … from …` header stays v1. Rejected: alternative wording/version line.

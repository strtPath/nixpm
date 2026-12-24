# Upgrade progress spec — live feedback for v2 `nixpm upgrade`

Status: SIGNED OFF — senior round-3 GO 9/10 at rev 3, 2026-12-17
(~/.hermes/reviews/nixpm-upgrade-progress-card-seniordev-verdict-r3.txt). Operator ruled the D-list
2026-12-17: D1=(b) filtered live stream of nix's stderr during the single `--all` call, D2=R1
mapping as written, D3=stderr, D4=preview unchanged for now, D5=heartbeat in. Rev 2 folded senior
round-1 NO-GO 5/10; rev 3 folds the senior round-2 GO 8/10 residual rulings H1, M1–M4, N1–N4 and
explicit rulings 1–10
(~/.hermes/reviews/nixpm-upgrade-progress-card-seniordev-verdict-r2.txt): trap clear in helper
scope, awk `fflush()`/read-loop flush seam, raw-capture observation and live-path post-processing
rows, large-volume early-exit fixture, pinned milestone edge sequences, FAIL+sleep / tick
validation / default-tick rows, split OUT/FAIL warning assertions, third warning family.
Implemented in #49.

Base: dev @ `d192b07ccdc73032571c1885f7c91bc1434b5d7b` (every line citation re-verified against this SHA; the installed `~/.local/bin/nixpm` sha256 `559f085e…` equals `git show d192b07:bin/nixpm`).

Scope: the v2 backend's `upgrade` verb, full (`nixpm upgrade`) and targeted (`nixpm upgrade <pkg>…`). v1 is untouched — `_upgrade_run` already streams nix output through `tee` (bin/nixpm:1493–1509). The implementation PR touches only `bin/nixpm` and `tests/run.sh`; no README/help/CHANGELOG/version edits (help's `upgrade` text and README's summary wording stay true; the test override env vars stay undocumented).

## Context (live probes)

Probed 2026-12-17 on the dev-tip build. At probe time the box ran nix 2.36.0 with 18 flake-sourced profile elements and 0 path elements (it moved to nix 2.36.1 later the same day; see the last bullet).

- Blank full upgrade today: `_upgrade_v2` prints `out "Upgrading all installed packages..."` (bin/nixpm:1133), then calls `_upgrade_run_v2` (1134), which runs nix with `2>"$errfile" >/dev/null` (853) and prints nothing more on success until the summary block (1181–1192). A live run's terminal stayed on that header while its hidden stderr file grew to 153,880 bytes / 1,778 lines.
- Targeted upgrades: `out "Upgrading ${pkg}..."` per name (1156), then the same silent call (1157); nothing until the summary (1181–1192).
- nix's stderr is the only progress source. Sample path (authoritative copy): `/home/opal/.hermes/reviews/nixpm-upgrade-progress-stderr-sample.log` (1,778 lines, 153,880 bytes, byte-identical to the scratch copy). Captured from `nix --extra-experimental-features nix-command --extra-experimental-features flakes profile upgrade --all --impure` — `--impure` and `NIXPKGS_ALLOW_UNFREE=1` are present only because this box has `NIXPM_ALLOW_UNFREE=true`; with the knob off, the flags are absent, the line shapes are the same.
  - line 1: `unpacking '<new nixpkgs tarball>' into the Git cache...`
  - lines 2–19: one `upgrading '<attrPath>' from flake '<old>' to '<new>'` per element — all 18 are out before any build/fetch line (a timestamped dry-run replay on 2.36.0 saw them arrive over 1.8s–20.1s, 0.2–1.9s apart);
  - line 20: `these 21 derivations will be built:` + 21 store paths (21–41); line 42: `these 1041 paths will be fetched (2.0 GiB download, 9.5 GiB unpacked):` + 1,041 paths (43–1083); then interleaved `copying path '<store-path>' from '<url>'...` (688 lines by the time the run stopped) and `building '<drv>'...` (7). There is no completion line for either, and nothing more while a local derivation builds (no `-L`).
  - stdout is empty for the call; rc 0.
- `profile upgrade --all --dry-run` (same flags `_nix_x_unfree` builds, 205–215): rc 0, 13.1s once / 20.2s on a repeat, 19 stderr lines, 0 stdout bytes (measured on 2.36.0).
- Suppression is deliberate for noise: warning lines must never be echoed live and are not counted as upgrades (comment, 842–845); the summary reads only `^upgrading ` lines from the full captured file (854, 1168–1179). The comment paraphrases the warning as `warning: path ... not added from a flake`; observed nix wordings — including, not exhaustive (a path-only throwaway profile on 2.36.1 also emitted `warning: Found some packages but none of them could be upgraded.`) — are `warning: Found package '<name>', but it was not added from a flake, so it can't be checked for upgrades!` and `warning: Found package '<name>', but it was added from a locked flake reference so it can't be upgraded!`. Live suppression covers every `^warning:` and `^error:` line.
- Size accounting (corrects rev 1's "≤ ~55 for the same stream"): the saved 1,778-line sample maps to exactly **33** live lines — 18 `Upgrading` + 2 phase headers + 7 `building` + 6 milestones (100–600). A completed run of that upgrade (21 derivations, 1,041 paths, milestones 100–1000 plus 1041) maps to **52** lines without heartbeat (18 + 2 + 21 + 11); the heartbeat adds one line per 10s elapsed, so there is no fixed upper bound.
- Test shim `tests/run.sh:111–120`: every `profile upgrade` call is intercepted; `NIXPM_TEST_UPGRADE_OUT` cats a fixture to stderr and exits 0, `NIXPM_TEST_UPGRADE_FAIL` exits with its rc after `NIXPM_TEST_UPGRADE_FAIL_OUT`; the search branch is 119, then `exit 0` at 120.
- Each profile mutation writes a new generation: a throwaway profile's `nix profile history` showed `Version 1` after add, `Version 2 <- 1` after remove (behavior re-verified live on 2.36.1 by the round-2 review; relevant to rejected D1(c)).
- Per-element cost probes (`--dry-run --impure`, 2.36.0): `nix build` for age 1.29s, bws 1.27s, python313Packages.vllm 5.05s; `nix eval …#<attr>.version` 0.22s. Those are the costs behind rejected D1(a).
- 2.36.1: line-template strings in the 2.36.1 binaries (`unpacking '%s'`, `upgrading '%s' from flake '%s' to '%s'`, `these %d derivations will be built:`, `these %d paths will be fetched (%s download, %s unpacked):`, `building '%s'`, `copying path '%s' from '%s'`) match the 2.36.0 shapes. The round-2 review satisfied the live check on the restarted 2.36.1 daemon: default-profile dry-run rc 0, 19 stderr lines, 0 stdout bytes, all 18 `upgrading` lines matching the anchored regex (plus suppressed `unpacking`), no warning family in that dry-run. A full 2.36.1 upgrade capture is unavailable under the read-only rule; implementation relies on the pinned contract plus the 2.36.0 sample and fixtures.

## Requirements

Operator-ruled 2026-12-17: D1=(b), D2=R1 mapping as written, D3=stderr, D4=preview unchanged for now, D5=heartbeat in. Every rule below is pinned; deviations are findings.

### R1 — live filtered progress mapping

Current: silence (Context).

Change: `_upgrade_v2` routes its two live calls through a new helper `_upgrade_run_v2_live <sumfile> <all|targeted> <cmd…>` (R4). While the command runs, nix's stderr streams through a line filter to **stderr**; the raw stream is captured byte-identically for post-processing (R2). The filter matches only these anchored EREs and emits exactly these lines in arrival order:

| nix stderr line (ERE) | live line (stderr) |
|---|---|
| `^upgrading '[^']+' from flake '[^']+' to '[^']+'$` | `  Upgrading <display>...` — `<display>=${attrPath##*.}`; `all` mode only (R4) |
| `^these [0-9]+ derivations will be built:$` | `  Building <N> derivation(s)...` — literal `(s)` even for N=1 |
| `^these ([0-9]+) paths will be fetched \((.*)\):$` — greedy detail | `  Fetching <N> path(s) (<detail>)...` — detail verbatim, safe for inner `)` |
| `^building '/nix/store/([0-9a-z]{32})-([^']+)\.drv'\.\.\.$` | `  building <name>` — capture 2 (32-char nix base32 hash; never hex `[0-9a-f]`; keep dots/dashes in the name: `builder.pl`, `python3-3.14.10-env`, `lrgp-rs`, `source`, `rsLXST`) |
| `^copying path ` | counted per the milestone rules; never printed raw |
| `^unpacking `, `^warning:`, `^error:`, every other line (including listed `  /nix/store/…` path lines and blank chatter) | suppressed live; captured only |

Notes:
- `upgrading` lines without the `from flake` clause are **not** live-mapped (suppressed live) but remain captured and summarised by the existing optional-flake summary regex.
- `<display>` deliberately takes the last dot segment (`kdePackages.filelight` → `filelight`, `python313Packages.vllm` → `vllm`), matching the existing summary rows and not the qualified `list` display; pin it with a fixture.
- `unpacking ... into the Git cache...` is suppressed. No warning/error line is ever echoed live; the failure excerpt and unfree hint stay on the existing post-run path (855–880, 873–880) and must not print twice. nix stdout stays discarded.

Milestone rules (with `copied` = cumulative count of `^copying path ` lines; `N` = capture from the most recent `these N paths will be fetched` header; `copied` never resets, lines are never deduplicated):
1. Every fetch header prints and sets `N`. Copying lines seen before any header increment `copied` silently; no milestone is printed until a positive numeric `N` is known.
2. On each copying line after incrementing `copied`, with a positive integer `N`:
   - `copied > N`: print nothing (overrun and duplicates stay silent, no `fetched 300/250`).
   - `copied == N`: print `  fetched <copied>/<N> paths...` once for that total; a total that was already reached is not printed again (if a later header arrives with `N <= copied`, it prints the header only).
   - `copied < N`: print `  fetched <copied>/<N> paths...` iff `copied` is a multiple of 100.
3. `N < 100`: the final line prints when `copied == N` (e.g. N=37 → `fetched 37/37` only).
4. `N` a multiple of 100: exactly one line at `copied == N` (e.g. N=100 → `fetched 100/100` once, not twice).
5. `N` not a multiple of 100: each multiple of 100 below `N`, then the final `N` (e.g. N=250 → `100/250`, `200/250`, `250/250`).
6. Multiple headers: cumulative `copied` is retained; milestones evaluate against the latest total; no reprint of a reached final.
7. Zero/absent total: the header prints (`Fetching 0 path(s) (...)...`); no milestone is ever printed for total 0, absent, or empty `N`.
8. Output is strictly stream order: a milestone prints on the copying line that reaches its count, before any later line. The sample has a `building` line at copy count 518, between the 500 and 600 milestones.

Acceptance:
- Fixture `upgrading 'legacyPackages.x86_64-linux.hello' from flake ... to ...` + versions `hello 1.0.0 2.0.0`: `nixpm upgrade` prints `  Upgrading hello...` on stderr before `==> Upgrades applied:` on stdout, and the summary row is unchanged.
- Multi-dot fixture `upgrading 'legacyPackages.x86_64-linux.kdePackages.filelight' ...`: `  Upgrading filelight...`.
- Non-flake fixture `upgrading 'legacyPackages.x86_64-linux.hello' from 'https://example/old' to 'https://example/new'` (no `from flake`): no live `  Upgrading ...` line; the existing summary still renders it.
- Leading-whitespace/prefix decoys (e.g. ` upgrading 'legacyPackages.x86_64-linux.hello' from flake 'A' to 'B'`, `_these 2 derivations will be built:`, `building '/nix/store/…'... extra`): none is live-mapped; every anchored ERE requires line start and line end.
- Phase/building fixture: `these 3 derivations will be built:`, the listed `  /nix/store/…` paths, `these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):`, its listed paths, three `building` lines with distinct real 32-char base32 hashes — `'/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'`, `'/nix/store/k4bzskch1ps0vms9xvnr28rb31rv8kn9-builder.pl.drv'`, `'/nix/store/ffrfd4zdglbz0zwrrsp73qx7yxghznad-python3-3.14.10-env.drv'` — and 250 unique `copying path '/nix/store/…' from 'https://cache.nixos.org'...` lines with **one listed `  /nix/store/…` line interleaved between copying lines at a 100-count boundary (e.g. between the 99th and 100th copying line)**: stderr has `  Building 3 derivation(s)...`, `  Fetching 250 path(s) (1.0 MiB download, 2.0 MiB unpacked)...`, `  building foo-1.0`, `  building builder.pl`, `  building python3-3.14.10-env`, and exactly `  fetched 100/250 paths...`, `  fetched 200/250 paths...`, `  fetched 250/250 paths...`; no raw `copying path` line and no listed path line appears live.
- Fetch detail containing `)`: header `these 2 paths will be fetched (1.0 GiB download (compressed), 2.0 GiB unpacked):` renders with the full detail through the final `):`.
- Milestone edge fixtures (each pins its explicit expected sequence): N=37 → only `  fetched 37/37 paths...`; N=100 → exactly one `  fetched 100/100 paths...`; **305** copying lines with N=250 → `100/250`, `200/250`, `250/250`, then nothing (catches a missing `copied > N` guard at `fetched 300/250`); two fetch headers N=250 then N=500 with the second header placed explicitly mid-stream → both headers print, `copied` cumulative, milestones evaluated against the new total, no reprint of a reached final; a header with `N <= copied` (falling total) prints header only; a copying line before any header stays silent but increments `copied`, and a later header keeps the cumulative count (a reset-on-header mutant is caught); `these 0 paths will be fetched (0 bytes download, 0 bytes unpacked):` followed by copying lines prints the header and never a milestone; duplicate identical copying lines are counted, never deduplicated; `these 1 derivations will be built:` prints `  Building 1 derivation(s)...` (literal `(s)`).
- Interleaved ordering fixture (N=600, one `building` line after the 500th copying line and before the 600th): line numbers show `fetched 500/600` < `building …` < `fetched 600/600` in stream order.
- Success (OUT) warning fixture with `unpacking ...`, both real warning wordings (flake-missing and locked-flake), the third `Found some packages...` family and an `error:` block: none of these lines appears live in either stream (the failure excerpt path does not run on rc 0); pin exact stdout/stderr.
- FAIL fixture (`NIXPM_TEST_UPGRADE_FAIL=7`) with live-mapped lines, `unpacking ...`, warning lines and two `error:` blocks: warning/unpacking lines absent live; final stderr is the existing header/warn lines plus the ≤12-line last-error-block excerpt exactly once (count-specific assertion), plus the unfree hint when applicable.

### R2 — capture, rc, and drain mechanics

Change: `_upgrade_run_v2_live` runs the command as a **synchronous pipeline**; no process substitution and no async reader:

```bash
if "$@" 2>&1 >/dev/null | tee "$errfile" | <total-filter> >&2; then
  rc=0
else
  st=("${PIPESTATUS[@]}"); rc=${st[0]}
fi
```

- The raw capture (`tee "$errfile"`) is byte-identical to nix's stderr — including a final line with no trailing newline — and is complete before any grep, summary, accounting, or `rm -f "$errfile"` runs (the pipeline itself is the drain barrier; a FIFO with an explicit wait is the equivalent alternative).
- The filter is total: reads every line to EOF (including a final unterminated line), flushes per line, never exits early (no `head`, no `grep -m`, no exit-on-match), and always exits 0. If `awk`, call `fflush()` after every emitted line (mapping and milestones) — plain awk block-buffers when stderr is a pipe/file; alternatively use `while IFS= read -r line || [[ -n "$line" ]]` + `printf`. A naive `while read` that drops an unterminated last line is not acceptable.
- `rc` is nix's rc (`PIPESTATUS[0]` or a dedicated rc file), never the filter's and never the pipeline's `$?`; no `|| rc=$?` after the pipeline under `set -euo pipefail`.
- nix stdout stays `/dev/null` (not merged into the filter or raw file).
- After the pipeline drains: existing `_upgrade_run_v2` post-processing runs unchanged (`grep -E "^upgrading "` into sumfile at 854, failure excerpt/unfree hint 855–880, temp-file removal 882, `return "$rc"` 883). `_v2_upgrade_summary`, `nupg`/`raw`/`shown`/`rebuilt` accounting, the unparseable-line warning, the path note and the summary block (1165–1197) are untouched. `_upgrade_run_v2_live` must expose the same post-processing behavior (sharing the quiet helper's implementation is preferred); the new error-anchor/no-newline/failure-excerpt rows drive `_upgrade_run_v2_live` directly or CLI `nixpm upgrade`, not only the quiet helper.
- `_upgrade_run_v2` keeps its current **quiet** behavior as the default; `_upgrade_run_v2_live` is an explicit opt-in used only by `_upgrade_v2` (R4).

Acceptance:
- Existing rows stay green with fixture-driven deltas only: preview 248–340, unfree 363–411, excerpt/helper/direct rows 413–560 (including the sourced `_upgrade_run_v2` success row at 550–560 that asserts zero stderr — this pins quiet-by-default), upgrade rows 921–1058, and the rc rows 282–285. `NIXPM_TEST_UPGRADE_FAIL=7` still yields rc 7 and the existing `upgrade failed (exit 7)` wording; excerpts stay byte-identical; up-to-date/path-note wording unchanged.
- Unique multi-line fixture (no duplicate lines) ending in `upgrading '…'` with no trailing newline: raw `$errfile` compares byte-identical to the fixture (`cmp`), the summary renders the final row, and the live view emits that final `  Upgrading …` line. `$errfile` is observed through a sourced-helper `rm` interceptor (a shell function `rm` copies the temp before calling `command rm`; no new production seam/hook in bin/nixpm) or an equivalent observed-pipeline test; the row drives `_upgrade_run_v2_live` / CLI `nixpm upgrade` so live-path temp cleanup and post-processing are covered.
- Newline-terminated multi-line fixture: raw capture byte-identical to the fixture; all live-mapped lines present, unmatched lines absent live.
- Error-anchor row via `_upgrade_run_v2_live` / CLI `nixpm upgrade`: fixture containing live-mapped lines plus two `error:` blocks with `NIXPM_TEST_UPGRADE_FAIL=7` still excerpts the last block (≤12 non-blank lines) exactly once from the raw file and adds the unfree hint when applicable.
- Large-volume early-exit fixture: ≥2,000 unique lines through `_upgrade_run_v2_live` / CLI `nixpm upgrade` with raw `cmp`, rc, and final-line assertions — a small fixture fits tee's pipe buffer, so only a large-volume row makes a filter-early-exit/SIGPIPE mutant (rc 141, truncated raw) redden.
- nix stdout sentinel: shim knob `NIXPM_TEST_UPGRADE_STDOUT="SENTINEL"` writes that line to stdout in the `profile upgrade` branch; the sentinel appears in neither stdout nor stderr and the summary is intact.
- rc from nix, not the filter: the FAIL=7 rows above and direct sourced-helper calls.

### R3 — heartbeat while a live call runs

Change: while `_upgrade_run_v2_live` runs (both modes), a background ticker prints `  upgrading... <n>s` to **stderr** at interval multiples — same 1s-sleep loop as `_build_search_index` (344–366), started before the pipeline, killed/waited immediately after the pipeline drains and before the summary. Trap cleanup runs in `_upgrade_run_v2_live`'s own scope: `trap - RETURN INT TERM` directly in the helper after stopping the ticker. Do not copy the nested `_stop_hb` trap-clear shape: on bash 5.3.20 a clear inside a nested function does not persist after the nested call (probed: `trap -p RETURN` remains and the leaked trap fires on later returns). `trap -p RETURN INT TERM` must be empty after the helper returns.

- Config default: `: "${NIXPM_UPGRADE_TICK_SECS:=10}"` in the config block beside the other `NIXPM_*` test hooks (with a test-hook comment, near lines 53–56), not documented in help/README. The ticker reads it into a local at start and validates a positive integer (empty, 0, or non-numeric falls back to 10).
- Test seam: the shim's `profile upgrade` branch (tests/run.sh:111) sleeps `NIXPM_TEST_UPGRADE_SLEEP` seconds at its top, before **both** the FAIL and OUT branches (non-negative integer, default 0; invalid falls back to 0).

Acceptance:
- Preview/quiet calls never start the ticker (R4 row).
- Slow row: `NIXPM_TEST_UPGRADE_SLEEP=3 NIXPM_UPGRADE_TICK_SECS=1`; capture stdout and stderr separately and assert `  upgrading... 1s` then `  upgrading... 2s` on stderr (line-number order; do not assert absence of `3s`) and no ticker line on stdout. For the "before the summary" ordering claim, use an additional combined capture (`2>&1`) — separate-file order is not assertable.
- FAIL+sleep row: `NIXPM_TEST_UPGRADE_SLEEP=2 NIXPM_UPGRADE_TICK_SECS=1 NIXPM_TEST_UPGRADE_FAIL=7`: stderr shows `  upgrading... 1s` before the failure output, proving sleep applies on the FAIL branch too.
- Fast/orphan row (never command substitution — an orphan ticker hangs it): capture to files, run a fast upgrade with `NIXPM_UPGRADE_TICK_SECS=1`, sleep 2s after return, assert no `  upgrading...` line in stderr; from a sourced helper, assert `trap -p RETURN INT TERM` is empty after `_upgrade_run_v2_live` returns.
- Default-tick row: fast upgrade with `NIXPM_UPGRADE_TICK_SECS` unset prints no ticker line; also check directly that the default interval resolves to 10 (sourced-helper read or a tick-10 probe) — "no immediate ticker" alone cannot distinguish 10 from another small value.
- Validation rows: empty/0/negative/non-numeric `NIXPM_UPGRADE_TICK_SECS` falls back to 10; empty/negative/non-numeric `NIXPM_TEST_UPGRADE_SLEEP` falls back to 0 (fast completion, no sleep).

### R4 — scope: preview quiet, targeted deduplicated, modes explicit

- `_upgrade_run_v2` stays quiet by default (current behavior); preview's call (896) is untouched and its rendered block (918–933) unchanged — no live lines and no ticker for preview (D4).
- `_upgrade_v2` calls `_upgrade_run_v2_live "$sumfile" all _nix_x_unfree profile upgrade --all` (replaces 1134) and `_upgrade_run_v2_live "$sumfile" targeted _nix_x_unfree profile upgrade "$key"` (replaces 1157).
  - `all` mode: every R1 mapping plus heartbeat.
  - `targeted` mode: every R1 mapping **except** the `upgrading`-row line, plus heartbeat.
- The targeted header `out "Upgrading ${pkg}..."` (1156) stays; with fixture `upgrading 'legacyPackages.x86_64-linux.hello' from flake ... to ...`, `Upgrading hello...` appears exactly once (the header), not twice; targeted phase/building/fetch lines and heartbeat still appear live on stderr.
- v1 `upgrade` untouched; implementation PR touches only `bin/nixpm` and `tests/run.sh`.

Acceptance:
- Preview-quiet row: drive the preview (`_preview_updates_v2` via the existing sourced/CLI preview fixture) with a live-family fixture plus `NIXPM_TEST_UPGRADE_SLEEP=2 NIXPM_UPGRADE_TICK_SECS=1`; assert the rendered summary is present (positive) and stdout/stderr contain zero live-family lines (`Upgrading …`, `Building …`, `Fetching …`, `fetched …`, `building …`) and zero ticker lines.
- Targeted row: `nixpm upgrade hello` with a fixture carrying the hello `upgrading` line, `these … derivations` / `these … paths will be fetched` headers and a `building` line, plus `NIXPM_TEST_UPGRADE_SLEEP=3 NIXPM_UPGRADE_TICK_SECS=1` (assert `  upgrading... 1s` then `2s`; or SLEEP=2 and assert `1s` only — 2s was missed 25/25 with SLEEP=2): stderr has phase/building/fetch lines and the pinned ticker lines; count of `Upgrading hello...` across both streams is exactly 1.
- Default-quiet row: direct sourced `_upgrade_run_v2` call with an `upgrading`-line fixture leaves stderr empty (existing 550–560 row) and prints no ticker line with `NIXPM_TEST_UPGRADE_SLEEP=2 NIXPM_UPGRADE_TICK_SECS=1`.

### R5 — tests and harness

- Baseline at d192b07 (frozen review worktree, 2026-12-17): `bash tests/run.sh` 585 pass / 0 fail; `shellcheck` 0.10.0 clean over `bin/nixpm tests/run.sh scripts/install.sh`; `make lint` rc 0. Re-measure the suite total on the final row set; suite green; shellcheck clean.
- Shim changes (tests/run.sh:111–120): add `NIXPM_TEST_UPGRADE_SLEEP` at the top of the `profile upgrade` branch (both FAIL/OUT paths); add `NIXPM_TEST_UPGRADE_STDOUT` writing its value to stdout in that branch (default unset). Keep OUT/FAIL semantics otherwise.
- Warning fixtures use nix's real wordings (not exhaustive; a path-only throwaway profile also emitted `warning: Found some packages but none of them could be upgraded.`): `warning: Found package 'foo', but it was not added from a flake, so it can't be checked for upgrades!` and `warning: Found package 'bar', but it was added from a locked flake reference so it can't be upgraded!`.
- Fixtures generated in-test use real shapes: 32-char base32 store hashes (distinct per path, e.g. `k4bzskch1ps0vms9xvnr28rb31rv8kn9`, `2jh9r3ra2lkw7v8a4lmp7mrki61zgall`, `ffrfd4zdglbz0zwrrsp73qx7yxghznad`), real `copying path '/nix/store/…' from 'https://cache.nixos.org'...` lines with unique paths, listed `  /nix/store/…` entries under both headers, multi-dot attrPaths, interleaved building/milestones, and unique lines when testing capture completeness (duplicates must not mask a dropped line).
- Rows required: all R1–R4 acceptance bullets above, including the pinned milestone edge sequences (N=37, N=100, N=250 with 305 copying lines, multiple/falling headers, copying-before-header continuation, zero-total with copying lines, duplicates, N=1 literal `(s)`, detail-with-`)`), leading-whitespace decoys, listed-path interleaving across a 100 boundary, the no-newline tail `cmp`/summary/live row through the `rm`-interceptor observation, the ≥2,000-line large-volume row, the stdout-sentinel row, the OUT/FAIL-split warning rows, the preview-quiet row, the targeted mode row, the slow/orphan/FAIL+sleep/default-tick/validation rows, the trap-clear sourced assertion, and the real-warning suppression row. Assert stdout and stderr separately wherever D3 matters (with a combined capture only where cross-stream order is asserted).
- Known existing rows that must stay green: preview 248–340, unfree 363–411, excerpt/helper/direct 413–560 (r3ok 550–560 pins quiet default), upgrade 921–1058, rc rows 282–285.

## Decisions (operator, 2026-12-17; unchanged in rev 2–3)

- **D1 — progress shape. RULED: (b)** — keep the single `profile upgrade --all` call and stream a filtered view of nix's own stderr (R1) plus the heartbeat; zero extra nix calls, parallelism, atomic apply and a single profile generation preserved. Rejected alternatives: (a) two-phase dry-run plan (13–20s) + per-element `nix build` (1.3–5.1s eval each) + final apply — the only shape giving true per-package completion, at ~+50s overhead and sequentialized builds; (c) per-element `profile upgrade <key>` loop — one evaluation and one profile generation per element (measured `Version 1 → Version 2` per mutation) and partial upgrades on mid-loop failure; (d) heartbeat only — no nix-derived progress.
- **D2 — live mapping. RULED: R1 table as written** — humanized lines (`Upgrading <display>...`, phase headers, `building <name>`, `fetched <count>/<N> paths...`), not raw nix stderr or phase-headers-only.
- **D3 — stream destination. RULED: stderr** — live progress and heartbeat on fd 2; nixpm's header/summary stay on stdout; matches nix's own convention and the search-index heartbeat (bin/nixpm:363).
- **D4 — preview. RULED: unchanged for now** — the `nixpm update` preview stays summary-only; may be revisited in a later card.
- **D5 — heartbeat. RULED: in** — 10s `  upgrading... <n>s` ticker with the R3 acceptance and R5 test seam (`NIXPM_TEST_UPGRADE_SLEEP`, `NIXPM_UPGRADE_TICK_SECS`).

# Upgrade progress spec — live feedback for v2 `nixpm upgrade`

Status: DRAFT rev 1 — awaiting operator rulings on D1–D5.

Base: dev @ `d192b07ccdc73032571c1885f7c91bc1434b5d7b` (every line citation re-verified against this SHA; the installed `~/.local/bin/nixpm` sha256 `559f085e…` equals `git show d192b07:bin/nixpm`).

Scope: the v2 backend's `upgrade` verb, full (`nixpm upgrade`) and targeted (`nixpm upgrade <pkg>…`). v1 is untouched — `_upgrade_run` already streams nix output through `tee` (bin/nixpm:1493–1508). No version bump or release prep in the feature PR.

## Context (live probes)

Probed 2026-12-17 on the dev-tip build (nix 2.36.0, 18 flake-sourced profile elements, 0 path elements):

- Blank full upgrade today: `_upgrade_v2` prints `out "Upgrading all installed packages..."` (bin/nixpm:1133), then calls `_upgrade_run_v2` (1134), which runs nix with `2>"$errfile" >/dev/null` (853) and prints nothing more on success until the summary block (1181–1192). A live run's terminal stayed on that header while its hidden stderr file grew to 153,880 bytes / 1,778 lines.
- Targeted upgrades: `out "Upgrading ${pkg}..."` per name (1156), then the same silent call (1157); nothing until the summary (1181–1192).
- nix's stderr for `nix --extra-experimental-features nix-command --extra-experimental-features flakes profile upgrade --all --impure` is the only progress source (captured sample: `~/.hermes/cache/scratch/nixpm-upgrade-all-stderr-sample.log`):
  - line 1: `unpacking '<new nixpkgs tarball>' into the Git cache...` (0.6s in a timestamped dry-run replay);
  - lines 2–19: one `upgrading '<attrPath>' from flake '<old>' to '<new>'` per element, arriving 1.8s–20.1s (0.2–1.9s apart) — all 18 are out before any build/fetch line;
  - line 20: `these 21 derivations will be built:` + 21 store paths (21–41); line 42: `these 1041 paths will be fetched (2.0 GiB download, 9.5 GiB unpacked):` + 1041 paths (43–1083); then interleaved `copying path '<store-path>' from '<url>'...` (688 seen when a run stopped) and `building '<drv>'...` (7). There is no completion line for either, and nothing more while a local derivation builds (no `-L`).
  - stdout is empty for the call; rc 0.
- `profile upgrade --all --dry-run` (same flags `_nix_x_unfree` builds, 205–215): rc 0, 13.1s once / 20.2s on a repeat, 19 stderr lines, 0 stdout bytes.
- Suppression is deliberate for noise: `warning: path ... not added from a flake` lines must never be echoed and are not counted as upgrades (comment, 842–845); the summary reads only `^upgrading ` lines from the full captured file (854, 1168–1179).
- Raw stream size vs live view: the sample is 1,778 lines; the R1 mapping below emits ≤ ~55 lines for the same stream (18 package lines + 2 phase headers + ≤ 21 building lines + ≤ 11 fetch milestones + optional heartbeat).
- Test shim `tests/run.sh:111–118`: every `profile upgrade` call is intercepted; `NIXPM_TEST_UPGRADE_OUT` cats a fixture to stderr and exits 0, `NIXPM_TEST_UPGRADE_FAIL` exits with its rc after `NIXPM_TEST_UPGRADE_FAIL_OUT`; anything else (`nix build`, …) falls through to `exit 0` (119–120).
- Each profile mutation writes a new generation: a throwaway profile's `nix profile history` showed `Version 1` after add, `Version 2 <- 1` after remove (relevant to D1(c)).
- Per-element cost probes (`--dry-run --impure` against the current pin): `nix build` for age 1.29s, bws 1.27s, python313Packages.vllm 5.05s; `nix eval …#<attr>.version` 0.22s. Those are the costs behind D1(a).

## Requirements

_Assume D1=(b), D2=R1 mapping, D3=stderr, D4=preview unchanged, D5=heartbeat in. If any D is ruled otherwise, the affected lines are rewritten before the senior round._

### R1 — live filtered progress during upgrade calls

Current: silence (Context).

Change: while a `profile upgrade` call made by `_upgrade_v2` runs (full `profile upgrade --all` at 1134, targeted `profile upgrade "$key"` at 1157), stream nix's stderr through a line filter to **stderr**, while still recording the complete raw stderr for post-processing. Exact mapping (nix 2.36 line shapes; unmatched lines are suppressed live and recorded only):

| nix stderr line | live line (stderr) |
|---|---|
| `upgrading '<attrPath>' from flake '<old>' to '<new>'` | `  Upgrading <display>...` — `<display>=${attrPath##*.}`; full-upgrade calls only (R4) |
| `these <N> derivations will be built:` | `  Building <N> derivation(s)...` |
| `these <N> paths will be fetched (<detail>):` | `  Fetching <N> path(s) (<detail>)...` |
| `building '/nix/store/<hash>-<name>.drv'...` | `  building <name>` (hash and `.drv` stripped) |
| `copying path ...` | count; at count 100, 200, … and at `<N>` (the announced fetch total): `  fetched <count>/<N> paths...` |

The `unpacking ... into the Git cache...` line is suppressed. No `warning:` or `error:` line is printed live; the failure excerpt and unfree hint stay on the existing `_upgrade_run_v2` path (855–880) and must not appear twice. nix stdout stays discarded.

Acceptance:
- Fixture `upgrading 'legacyPackages.x86_64-linux.hello' from flake ... to ...` with versions `hello 1.0.0 2.0.0`: `nixpm upgrade` prints `  Upgrading hello...` before `==> Upgrades applied:`, and the existing rendered summary row is unchanged.
- Fixture with `these 3 derivations will be built:`, `these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):`, 250 `copying path ...` lines and one `building '/nix/store/<32 hex>-foo-1.0.drv'...` line: output contains `  Building 3 derivation(s)...`, `  Fetching 250 path(s) (1.0 MiB download, 2.0 MiB unpacked)...`, `  building foo-1.0`, and exactly `  fetched 100/250 paths...`, `  fetched 200/250 paths...`, `  fetched 250/250 paths...`; no raw `copying path` line is printed live.
- Fixture carrying `unpacking ...`, `warning: path ... not added from a flake` and an `error: ...` block: none of those lines appears live; on `NIXPM_TEST_UPGRADE_FAIL` the existing ≤12-line last-error-block excerpt still prints exactly once (plus the unfree hint when applicable, 873–880).
- Unknown/chatter lines (e.g. `warning: foo`, a malformed `building` line) are silent live but stay in the captured file: summary counts (`nupg`/`raw`) and the unparseable-line warning are unchanged.

### R2 — capture, rc and post-processing unchanged

Change: raw stderr capture stays complete and line-preserving in the temp file before any parse; nix's rc propagates unchanged (`7`, `143`, …); `_v2_upgrade_summary`, `nupg`/`raw`/`shown`/`rebuilt` accounting, the unparseable-line warning, the path note and the summary block (1165–1197) are untouched. No new external dependency.

Acceptance:
- Every existing upgrade, preview and unfree row (`tests/run.sh:886–1058`) stays green with fixture-driven deltas only: `NIXPM_TEST_UPGRADE_FAIL=7` still yields rc 7 and the existing `upgrade failed (exit 7)` wording; `NIXPM_TEST_UPGRADE_FAIL_OUT` excerpts are byte-identical; up-to-date and path-note wording unchanged.
- A fixture whose last line has no trailing newline still leaves the raw capture complete enough for the existing summary (line-preserving capture).
- The reprocessed error excerpt still anchors on the last `error:` line after a stream that contained live-filtered lines.

### R3 — heartbeat while a live call runs

Change: while a live-streamed upgrade call runs, a ticker prints `  upgrading... <n>s` to stderr at 10s multiples — same 1s-sleep loop and `_stop_hb` RETURN/INT/TERM trap shape as `_build_search_index` (344–366), including the "clear the traps" rule (352–355) so no ticker outlives the helper or bleeds into the next command. Calls shorter than one interval print no ticker line.

Acceptance:
- Fast shim upgrade: no `  upgrading...` line appears, and a command run immediately after in the same test sees none.
- With the D5 test seam (shim sleep 2s, tick interval 1s): ticker lines appear before the summary; deleting the ticker reddens the row; default interval is 10.

### R4 — scope: preview quiet, targeted deduplicated

- `_preview_updates_v2`'s dry run (896) and the `nixpm update` prompt stay summary-only (no live lines, no heartbeat; rendered block at 918–933 unchanged).
- Targeted calls (1157) use the same live filter but suppress the `upgrading`-row mapping: the `out "Upgrading ${pkg}..."` header (1156) already names the package, so with fixture `upgrading 'legacyPackages.x86_64-linux.hello' ...` the string `Upgrading hello...` appears once, not twice. Phase/building/fetch lines appear for targeted calls identically.
- v1 `upgrade` path untouched; v2 only.

### R5 — tests and harness

- No shim rewrite: `NIXPM_TEST_UPGRADE_OUT` / `NIXPM_TEST_UPGRADE_FAIL` (tests/run.sh:111–118) feed the filter as fixtures. The 250-line copying fixture is generated in-test (printf loop), not stored as a literal.
- The warning fixture uses the exact noise wording named in the bin/nixpm:843–844 contract (`warning: path ... not added from a flake`).
- If D5 keeps the heartbeat, add shim `NIXPM_TEST_UPGRADE_SLEEP` (sleep that many seconds before emitting the fixture/exit 0; default 0) and a test-only tick-interval override (e.g. `NIXPM_UPGRADE_TICK_SECS`, default 10, read where the ticker starts, not documented in help/README).
- Add rows for R1 mapping, R2 integrity, R3 heartbeat seam, R4 scoping; re-measure the suite total on the final row set; suite green; shellcheck clean.

## Open decisions

- **D1 — progress shape.** (a) Two-phase: `profile upgrade --all --dry-run` plan (measured 13–20s) → per-element `nix build` (measured 1.3–5.1s eval each; loses cross-package parallelism; roughly +50s overhead) → one final `profile upgrade --all` apply. Gives true per-package start/finish lines, one profile generation, and no profile change until apply succeeds. (b) **[recommended]** Keep the single `profile upgrade --all` call; stream a filtered view of nix's own stderr (R1) plus heartbeat. Zero extra nix calls; parallelism, atomic apply and single generation preserved; shows the 18 `upgrading` lines arriving over ~20s and live build/fetch progress; no per-package completion events, because nix's `--all` is one batch and the final summary reports results. (c) Loop `nix profile upgrade <key>` per element, reusing the targeted loop: true per-package boundaries, but one evaluation and one profile generation per element (measured `Version 1 → Version 2` per mutation) and partial upgrades on mid-loop failure. (d) Heartbeat only, no nix-derived lines. **Recommended: (b)** — it removes the blank wait without changing what nix does or how many generations appear; (a) is the only shape that manufactures per-package completion, at the measured cost.
- **D2 — live mapping.** Humanized R1 table (recommended) vs raw nix stderr pass-through (v1-`tee` style, 1,778 lines including every `copying path`) vs phase headers only (no building lines or fetch milestones). Wording/format changes are a one-line edit before review.
- **D3 — stream destination.** stderr (recommended: matches nix's progress convention and the search-index heartbeat at 363; stdout keeps nixpm's narrative and summary) vs stdout beside `out`/`info`.
- **D4 — preview.** Keep the `nixpm update` preview silent during its dry run (recommended; it has its own rendered block at 918–933) vs stream the preview dry run too. Recommend unchanged.
- **D5 — heartbeat.** Include the 10s `  upgrading... <n>s` ticker (recommended: nix's stderr goes silent after a `building` line while a local build runs, which is the blank-wait complaint) vs drop it. If kept, specify the R5 test seam (shim sleep knob + test-only tick-interval override).

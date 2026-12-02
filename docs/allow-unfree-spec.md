# nixpm unfree-package eval (allow_unfree knob) — design spec, rev 2

Status: REV 1 NO-GO, 8 blockers (seniordev 2026-12-02, verdict:
~/.hermes/reviews/nixpm-unfree-spec-seniordev-verdict-r1.txt). Rev 2
closes B1–B8 and folds recommendations N1–N8; none of it changes the
D1 ruling. Tracked as issue #17. D1 ruled by operator 2026-12-02:
mechanism (a) — config knob drives `NIXPKGS_ALLOW_UNFREE=1` plus
`--impure` at the instantiating call sites; no always-on override, no
fail-only policy. D2–D4 remain open with recommendations. Depends on:
#16 (silent set-e abort), which lands first. Line citations re-
verified against bin/nixpm @ dev (9f23b2e) by author and reviewer.

## Context

1. The wall. The live profile carries `bws` and `ratspeak`, which
   nixpkgs marks unfree. Any v2 verb that instantiates those flake
   elements dies on the license assert (`customisation.nix:421`,
   `assert condition;` on `drv.drvPath`; the package is
   `pkgs/by-name/bw/bws/package.nix:68`):

       error: Refusing to evaluate package 'bws-2.1.0' in ...:68
              because it has an unfree license (‘unfree’)

   Which of the two levers (env var, `--impure`) actually does the
   work depends on the user's nixpkgs config, and this box confounds
   them: `~/.config/nixpkgs/config.nix` here is `{ allowUnfree = true; }`
   (verified), and nixpkgs reads that file only under impure eval
   (`pkgs/top-level/impure.nix`, lines ~26–31). So on this box:

       pure                       rc=1  (config.nix invisible)
       env only, pure             rc=1  (getEnv hidden from pure eval)
       --impure only              rc=0  (config.nix supplies allowUnfree)

   and in a clean HOME holding only the registry pin (no config.nix):

       --impure only              rc=1, unfree marker present
       env + --impure             rc=0

   Both halves of the knob are therefore required; verifying with
   `--impure` alone on a box that has an allowUnfree config.nix gives
   a false green. With env + `--impure` (`--impure` placed AFTER the
   subcommand — see R2) the live dry run returns rc=0 and exactly one
   upgrade line (it will age out once tk is upgraded):

       upgrading 'legacyPackages.x86_64-linux.tk' from flake
       '...nixpkgs-26.11pre1125912.93a9ed0a8660...narHash=sha256-tFv...'
       to '...nixpkgs-27.05pre1133810.478c8314389e...narHash=sha256-Nk%'

2. Scope is narrow. Pure eval of an unfree package's attributes
   SUCCEEDS on nix 2.36: `nix eval nixpkgs#bws.name` -> `bws-2.1.0`,
   `nix eval --json nixpkgs#bws.meta` -> full metadata (`"unfree":
   true` inside), and `nix search nixpkgs '^bws$'` lists it. The
   assert fires only when nix forces `drvPath` — at instantiation.
   Three functions host exactly four instantiating call sites:
   `_preview_updates_v2` (line 710), `_install_v2` (line 741),
   `_upgrade_v2` `--all` (line 858) and per-key (line 876). All other
   `_nix_x` uses were audited (search 335/983, path-info 450, profile
   list 534, registry 649/663/664, remove 762, flake update 1100,
   meta eval 1274) and force nothing.

3. What `--impure` does and does not loosen. The nixpkgs SOURCE
   stays pinned: pure and impure `nix eval nixpkgs#lib.version` both
   answer `27.05.20261201.478c831`, and a knob-on dry run's "to" side
   is the narHash-pinned tarball. But `--impure` also re-enables the
   user's own `~/.config/nixpkgs/config.nix`, `packageOverrides`
   included: with a scratch config containing an override, `eval
   nixpkgs#hello.name` answered `hello-OVERRIDDEN-2.12.3` where the
   pure eval answered `hello-2.12.3`. So the knob cannot change which
   nixpkgs snapshot is used, but overrides the user has configured
   will start applying to the instantiating verbs. nixpm never writes
   that file. Maintainer note: impure eval is also sensitive to
   NIX_PATH, registry env, and `NIXPKGS_ALLOW_*` settings; bug
   reports involving the knob should include `nix config show` and
   the config.nix content.

4. v1 needs nothing. `nix-env` reads config.nix today — that is why
   v1 behaved on this box. House rule: v1 code paths stay literally
   untouched; the knob is v2-only.

5. Where nix's stderr goes today differs per path, and rev 1 got
   this wrong. The upgrade paths genuinely swallow it:
   `_upgrade_run_v2` (688–699) captures stderr to a temp file
   (`2>"$errfile"` at 695), greps only `upgrading` lines, and `rm -f`s
   the rest (697). Install does NOT: line 741 runs with no
   redirection, so nix's full error already streams live to the user;
   only the two-line `die` note (742) is generic. Capturing install's
   stderr would suppress live download/build progress and would sweep
   up the `warning: 'install' is a deprecated alias for 'add'` line
   nix 2.36 emits on every call. R3/R4 below therefore cover the
   upgrade paths only; install's live stderr stays as is.

## Requirements

R1 — the knob exists and is documented in both places knobs live.
Current: config defaults at 47–53 (`: "${NIXPM_...:=default}"`; 44/46
use the `:-` read form), sourced from `~/.config/nixpm/config`
(41–42). No unfree setting.
Change: `: "${NIXPM_ALLOW_UNFREE:=false}"` in that block; a line in
the README config example (heading 174, fence 178–197); and
`cmd_help`'s Configuration block (1538–1546), which lists every other
knob — omitting it there ships a knob `nixpm help` hides.
Acceptance: unset → nix argv and environment byte-identical to today
(asserted per the full-line rules in Testing); set via config file or
env → visible to the nix shim per R2.

R2 — the four call sites honour the knob.
Current: `_nix_x profile upgrade --all --dry-run` (710); `_nix_x
profile install "${NIXPM_NIXPKGS}#${pkg}"` (741); `_nix_x profile
upgrade --all` (858); `_nix_x profile upgrade "$key"` (876).
Change: one helper next to `_nix_x` (176–179), e.g.

    _nix_x_unfree() {
      if [[ "${NIXPM_ALLOW_UNFREE,,}" =~ ^(1|true|yes)$ ]]; then
        NIXPKGS_ALLOW_UNFREE=1 _nix_x "$@" --impure
      else
        _nix_x "$@"
      fi
    }

Two hard mechanics, both verified on this box:
* `--impure` is a SUBCOMMAND flag in nix 2.36 — appended as the last
  argv token, never among the leading `--extra-experimental-features`
  flags, where nix dies with `unrecognised flag '--impure'`.
* The env var is set as a per-command prefix only. A global export
  would silently make every other nix call impure, voiding R5 and
  making the shim's per-invocation assertion meaningless.

Switch exactly four call lines in three functions: 710, 741, 858,
876. Do NOT switch the registry pin (649/664; line 684 is a comment)
or `_profile_list_json` (534) — they evaluate no packages. Watch
item: `nix search` (335/983) full-evals every attribute's meta; if a
future nixpkgs ever forces drvPath inside meta, search becomes a
fifth site — pin that assumption in a comment at the helper.
Acceptance: per-site knob-off fixture asserting the exact full logged
line (`grep -qx`, see Testing) and knob-on fixture asserting
`--impure` present and the shim-visible env value `1`; flipping the
helper predicate (mutation guard) fails at least one fixture per site.

R3 — upgrade failures print nix's reason (upgrade paths only).
Current: `_upgrade_run_v2` discards the captured stderr (695–697).
Change: when the captured nix call exits non-zero, print an anchored
excerpt to stderr, two-space indented: take the LAST block of the
captured stderr starting at the last line matching
`^[[:space:]]*error:` through EOF, capped at the last 12 lines, with
a leading marker line `  ... N earlier lines omitted ...` when the
block was longer, and leading blank lines stripped. Remove the temp
file after the excerpt, never before. The anchor sits at the END
because nix puts the reason last and the noise first: the live unfree
block is 40 lines (reason at line 19), and nix 2.36's `unpacking ...
into the Git cache` chatter — present even on successful runs — sits
at line 1; a head excerpt would ship the art and hide the reason.
Callers' own warns stay; `nix profile dry run failed (exit N)` is
already on dev (added by 9f23b2e) — this gives it a body.
Acceptance: shim exits 1 with a multi-line error block (needs the
Testing prerequisite on shim ordering) → excerpt appears verbatim,
contains the `error:` reason line, marker appears when the block was
over the cap; success path emits zero new lines; the temp file is
removed on every branch (mutate: drop the excerpt → fixture fails).

R4 — the unfree case names the knob (upgrade paths only).
Current: nothing connects the failure to a fix.
Change: when the captured stderr contains the fixed string
`has an unfree license` (live text continues ` (‘unfree’)` with
typographic quotes — keep the marker quote-free and do not "fix" the
transcript), additionally print, following D2's accepted grammar:
`To manage these with nixpm, set NIXPM_ALLOW_UNFREE=true (or 1) in
~/.config/nixpm/config — see README.` Install already shows nix's own
reason live but gets no knob hint (no capture to grep without
regressing build progress — decided, per Context 5).
Acceptance: fixture whose shim stderr contains the marker → hint
printed; a fixture with a different failure (e.g. `not-found`) → no
hint; match is `grep -F`.

R5 — nothing else moves.
Allowed diff: the config block, the helper definition, the four call
lines, `_upgrade_run_v2`'s failure path, the README example block,
`cmd_help`'s Configuration block, and tests. Zero-v1-call and
zero-nix assertions for list/apps stay green (the `v1calls` and
zero-nix greps at tests/run.sh 312/317/324/338/345/371 — note there
is no `which` verb; rev 1 named one).

## Testing prerequisites (suite mechanics this spec depends on)

The shim harness (`make test` baseline: 138 pass / 0 fail on dev) is
capable, but three changes are required first:

1. Shim logs the env, not just argv: the shim logs only `nix $*`
   (tests/run.sh:43), making R2's env half untestable. Add a
   companion log line, e.g. `env NIXPKGS_ALLOW_UNFREE=${NIXPKGS_ALLOW_UNFREE-<unset>}`.
2. Shim FAIL ordering: the upgrade FAIL branch exits BEFORE echoing
   the multi-line fixture (:51–54), so R3/R4's "exits 1 with an error
   block" fixtures are inexpressible. Flip the ordering or add a
   dedicated FAIL_OUT knob.
3. Full-line argv assertions: existing call-shape checks are
   substring greps (:168, :323, :369) that still match with
   `--impure` appended. All new knob-off assertions must use
   `grep -qx` on the complete logged line (the idiom already exists
   at :150), or the mutation guard passes vacuously.

Knob-on fixtures per site: 741 install; 710 via the sourced
`_preview_updates_v2` helper (as :164 does — the interactive TTY gate
at 1126 makes the preview otherwise unreachable through `nixpm update`
in tests); 858 upgrade --all with a jq plist and
`NIXPM_MIN_INDEX_MEM_MB=0`; 876 targeted upgrade (as :367 does).

## Sequencing

Branch after #16 merges. #16's fix lands in `_v2_upgrade_summary`
(593–599), `_preview_updates_v2` (713–719) and `_upgrade_v2`
(884–887) — two of the three functions hosting this spec's call
sites, plus the shared renderer they all funnel through. It does not
touch `_upgrade_run_v2` or `_install_v2`. Branching after it avoids
conflicts on all three shared hunks.

Live smoke (this box, after implementation): with the knob on,
`./bin/nixpm update` under a pty (`script -qec`) → rc 0 and a
non-empty upgrade summary; with the knob off → the R3 excerpt plus
the R4 hint, rc 1. Assert exit code and summary presence, not the
`tk` row — as of 2026-12-02 tk is the only pending upgrade left and
the assertion will age out. Note `nixpm update` on v2 re-pins the
registry first (649), so it is not strictly a read-only probe.

## Decisions

D1 — mechanism. RULED (operator, 2026-12-02): (a) explicit config
knob driving env + `--impure`. (b) always-on rejected — silently
overrides nix's licence policy for everyone. (c) fail-only rejected —
the profile already contains unfree elements, so upgrade would stay
permanently dead on boxes like this one. Caveat recorded: the knob is
not scoped to unfree packages; it re-enables the user's whole nixpkgs
config (Context 3).

D2 — knob value grammar. OPEN. Recommendation now: accept
`1|true|yes` case-insensitively, and warn once on any other non-empty
value ("NIXPM_ALLOW_UNFREE=<v> not recognised; treating as off").
nix's own convention is `1` (check-meta compares `getEnv
"NIXPKGS_ALLOW_UNFREE" == "1"`), so users copying nix docs into the
config would otherwise get a silent no-op. R4's hint text follows this
ruling. (Rev 1 recommended literal `true` only.)

D3 — excerpt window. OPEN. Recommendation: last `error:` block
through EOF, cap 12 lines, truncation marker ABOVE the excerpt —
the reason sits at line 19 of the live 40-line block, so head-cut
windows hide it. (Rev 1's "17 lines from the error line" was wrong:
the live block is 40 lines, the error at line 1 of that block, the
reason at line 19.)

D4 — R4 hint. OPEN. Recommendation: keep — this is precisely the
failure users cannot self-diagnose, and the match is one `grep -F`.
Alternative: omit and let R3's excerpt carry nix's own a/b/c guidance
(which names env vars nixpm hides, not the knob).

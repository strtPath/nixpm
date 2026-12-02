# nixpm unfree-package eval (allow_unfree knob) — design spec, rev 1

Status: DRAFT rev 1 (2026-12-02). Tracked as issue #17. D1 ruled by
operator 2026-12-02: mechanism (a) — a nixpm config knob drives the
eval verbs with `NIXPKGS_ALLOW_UNFREE=1` plus `--impure`; no always-on
override, no fail-only policy. Line citations re-verified against
bin/nixpm @ dev (9f23b2e). All probes below ran live on this box
(nix 2.36.0, default profile, 18 elements) on 2026-12-02.
Depends on: #16 (silent set-e abort) landing first — this spec edits
the same functions.

## Context

1. The wall. The live profile carries `bws` and `ratspeak`, which
   nixpkgs marks unfree. Any v2 verb that re-evaluates those flake
   elements dies on the license assert (`customisation.nix:421`,
   `assert condition;` on `drv.drvPath`):

       $ nix ... profile upgrade --all --dry-run        # rc = 1
       error: Refusing to evaluate package 'bws-2.1.0' in ...:68
             because it has an unfree license ('unfree')

   With the env exported but eval still pure, rc stays 1 — pure eval
   hides `NIXPKGS_ALLOW_UNFREE` from nixpkgs' `getEnv`. With env AND
   `--impure`, rc 0, no error, and exactly one upgrade line (verified
   against the live profile; it will age out once tk is upgraded):

       upgrading 'legacyPackages.x86_64-linux.tk' from flake
       '...nixpkgs-26.11pre1125912.93a9ed0a8660...narHash=sha256-tFv...'
       to '...nixpkgs-27.05pre1133810.478c8314389e...narHash=sha256-Nk%'

2. Scope is narrower than issue #17 assumed. Pure eval of an unfree
   package's attributes SUCCEEDS on this box: `nix eval nixpkgs#bws.name`
   → `bws-2.1.0`, `nix eval --json nixpkgs#bws.meta` → full metadata
   (`"unfree": true` in meta), and `nix search nixpkgs '^bws$'` lists
   it. The assert fires only when nix forces `drvPath` — i.e. when
   instantiating. Only three code sites instantiate flake derivations:
   `_install_v2` install call (line 741), `_preview_updates_v2` dry run
   (line 710), `_upgrade_v2` `--all` (line 858) and per-key (line 876).
   `search`, `info`, `registry pin`, `list`, `apps`, `remove` need
   nothing.

3. `--impure` does not loosen the pin. The registry pin (spec v2 R1)
   is honoured by impure eval: pure and impure `nix eval nixpkgs#lib.version`
   both answer `27.05.20261201.478c831`, and a throwaway
   `profile add --profile /tmp/... --impure nixpkgs#hello` recorded
   `originalUrl: flake:nixpkgs` with the same narHash-pinned tarball
   URL (then destroyed). The knob cannot install anything the pin
   would not have installed.

4. v1 needs nothing. `nix-env` reads `~/.config/nixpkgs/config.nix`,
   which already carries `allowUnfree = true` on this box — v1
   behaved; v2's pure flake eval bypassed it. House rule: v1 code
   paths stay literally untouched.

5. The swallowed reason. `_upgrade_run_v2` (688–699) pipes nix's
   stderr to a temp file, greps only `upgrading` lines out of it, then
   `rm -f`s it; `_install_v2`'s failure path (743–745) prints a
   generic "Install failed" note. In every failure the user sees no
   reason at all. Fixing visibility is independent of the knob and is
   required regardless of D1.

## Requirements

R1 — the knob exists.
Current: config globals at 44–53 (`: "${NIXPM_...:=default}"`), sourced
from `~/.config/nixpm/config` (41–42). No unfree setting.
Change: `: "${NIXPM_ALLOW_UNFREE:=false}"` in that block. Documented
in the README config example (README ~176–186).
Acceptance: unset → byte-identical behaviour to today (fixture asserts
nix argv and env unchanged); set via config file or env → visible to
the nix shim per R2.

R2 — the three instantiate sites honour the knob.
Current: `_nix_x profile install "${NIXPM_NIXPKGS}#${pkg}"` (741);
`_nix_x profile upgrade --all --dry-run` (710); `_nix_x profile
upgrade --all` (858); `_nix_x profile upgrade "$key"` (876).
Change: one helper next to `_nix_x` (176): when `NIXPM_ALLOW_UNFREE`
is on, run the same nix call with `--impure` added after the feature
flags and `NIXPKGS_ALLOW_UNFREE=1` in the child's environment; when
off, produce the exact current `_nix_x` argv. Only lines 710, 741,
858, 876 switch to it. `_update_index_v2`'s `registry pin` (684) does
NOT switch — pinning evaluates no packages.
Acceptance: shim logs argv and `NIXPKGS_ALLOW_UNFREE` (shim sees the
exported value): knob on → `--impure` present in argv and env var `1`
at all four sites; knob off → no `--impure`, env var absent. Flipping
the helper's predicate (mutation guard) fails at least one fixture
per site.

R3 — failures print nix's reason.
Current: `_upgrade_run_v2` discards stderr content (692–696);
`_install_v2` failure note carries none of it.
Change: when the nix call exits non-zero in `_upgrade_run_v2` or
`_install_v2`, echo the first 10 lines of the captured stderr to
stderr, two-space indented, before the caller's own `warn`/`die`.
Success paths print nothing extra. The temp file is removed after the
excerpt, never before.
Acceptance: shim exits 1 with a multi-line error block → excerpt
appears on stderr verbatim under the existing `nix profile dry run
failed (exit N)` warn (from #16); success path emits zero new lines;
`rm -f` still happens on every branch (mutate: drop the excerpt →
fixture fails).

R4 — the unfree case names the knob.
Current: nothing connects the failure to a fix.
Change: when the captured stderr contains the literal substring
`has an unfree license` (verified in the live error text, Context 1),
additionally print:
`To manage these with nixpm, set NIXPM_ALLOW_UNFREE=true in
~/.config/nixpm/config (they were installed with nix's own unfree
exception; see README).`
Acceptance: fixture whose shim stderr contains the marker → hint
printed; a fixture with a different failure (e.g. `not-found`) → no
hint. Marker match is fixed-string (`grep -F`).

R5 — nothing else moves.
v1 paths, `search`, `info`, `list`, `apps`, `remove`, `registry pin`
unchanged (Context 2: none instantiates flake derivations; house rule:
v1 frozen).
Acceptance: diff touches only the config block, the helper definition,
the four call sites, `_upgrade_run_v2`/`_install_v2` failure paths,
README, tests. Zero-nix-call assertions for list/apps/which stay green.

## Decisions

D1 — mechanism. RULED (operator, 2026-12-02): (a) explicit config
knob driving env + `--impure`. (b) always-on was rejected — silently
overrides nix's licence policy for every user. (c) fail-only was
rejected — the profile already contains unfree elements, so upgrade
would stay permanently dead on boxes like this one.

D2 — knob value grammar. Recommendation: exact string `true` enables,
anything else (including unset) means off — matches how
`NIXPM_RESTART_MENU` compares literals today (98–158). Alternative:
accept `1|yes|true`; one extra pattern, some users will reach for it.

D3 — excerpt length (R3). Recommendation: 10 lines + a truncation
marker line when stderr was longer; the live unfree block is ~17
lines starting at the `error:` line, so 10 covers the reason plus
nix's own option (a). Alternative: full stderr — noisier for ordinary
failures like network hiccups.

D4 — R4 hint. Recommendation: keep it — this is precisely the
failure users cannot self-diagnose, and the match is one `grep -F`.
Alternative: omit and let R3's excerpt carry nix's own a/b/c guidance
(which names env vars nixpm hides, not the knob).

## Sequencing and testing

This spec assumes #16 already landed (it rewrites the summary/rc
logic in the same three functions); its PR branches after that merge.
Suite additions per the repo's shim pattern: knob-off fixture pinning
byte-identical argv; knob-on fixture per call site; failure-excerpt
and unfree-hint fixtures; README grep for the knob name. Live smoke
(read-only) on this box before PR: knob on → `./bin/nixpm update`
preview completes and prints the upgrade list (tk row as of 2026-12-02);
knob off → same command shows the excerpt plus the unfree hint.

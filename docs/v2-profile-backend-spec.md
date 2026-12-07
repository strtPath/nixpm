# nixpm v2 user environments (nix profile) — design spec, rev 7

Status: REV 5 — SIGNED OFF. Senior GO 2026-12-01 (the rev 6 and rev 7
addenda below are corrections verified in code review and by tests; no
design change). (verdict:
~/.hermes/reviews/nixpm-v2-spec-seniordev-verdict-r5.txt). D1–D4
ruled by operator 2026-12-01: backend (b) registry-native; update
pins via `nix registry pin`; all affected verbs in one PR; no
backend override knob. Review chain: round 1 NO-GO, 8 blockers
(folded in rev 2, B4/B6 residuals completed in rev 3); round 2
NO-GO, three text blockers (closed in rev 3); round 3 NO-GO,
text-only, design declared GO-able (closed in rev 4); round 4
NO-GO, one sentence — G1 dead narrowing regex (corrected pattern
re-run on this box) plus G2 label (closed in rev 5); round 5 GO.
Next: implementation card, then code in a fresh session. Tracked as
issue #13.

Rev 6 (2026-12-02) — implementation corrections, found while building
and reviewing the code:

1. The v3 profile format DOES record flake provenance. A flake-sourced
   element carries `attrPath`/`originalUrl`/`url`; a path install or a
   converted nix-env element carries only `active`/`priority`/
   `storePaths`. nix's own `profile upgrade --all --dry-run` warns
   "not added from a flake, so it can't be checked for upgrades" for
   exactly the elements without `originalUrl` (verified on this box:
   18 elements, 17 warned, `tk` the only flake-sourced one). The
   round-1 review premise that v3 has no distinguishing field came
   from a profile where every element was a nix-env import. The
   predicate is therefore `(.originalUrl // "") == ""`.
2. nix 2.36's upgrade line is
   `upgrading '<attrPath>' from flake '<old>' to '<new>'` (the format
   string in the binary). Every release from 2.15 through 2.36 emits
   the `flake` keyword; the regex keeps it optional only as defence.
3. A same-name flake install over a path element does NOT sit alongside
   it: nix fails with a file-conflict error and the element count does
   not change. The install notice must therefore advise
   remove-then-install, which is also what the R4 path block already
   says.
Line citations re-verified against bin/nixpm @ dev (83f0703,
v0.3.1); `_realpath` corrected to line 436 (435 is its comment).

Rev 7 (2026-12-03) — issue #16 correction, found in a live audit after
the merge:

1. `_v2_upgrade_summary` on an empty summary file exits 1 under
   `set -euo pipefail` (no-match grep through a pipeline). The preview's
   `summary="$(...)"` assignment then aborts the whole verb before its
   rc check: `nixpm update` on a box where the dry run yields no
   upgrade lines (or fails outright) died silently with rc 1. v1's
   `_preview_updates` carries the `|| true` guard and the same lesson
   in a comment; the v2 port dropped it.

2. "no blanket ok" left an empty successful run indistinguishable from
   a silent failure. Rev 7 narrows the suppression: when the profile
   has NO path elements and the run is a full upgrade (no package
   arguments), every element was checked (the update preview's dry run,
   or upgrade's own --all scan), and the v2 branches
   emit v1's two honest lines; with any path element the suppression
   stands, because nix never checked those elements and no line may
   claim they are current, and a targeted upgrade reports only what it
   upgraded.

The rc contract is unchanged: failures still propagate. R4 carries the
inline amendment; tests pin both directions (flake-only fixture must
show the line, mixed fixture must not — mutant-verified).


## Context

A profile created or touched by `nix profile` (version-2 user
environment) breaks every nixpm verb that shells out to nix-env. The
failure is uglier than "dies": `nixpm apps` (bin/nixpm:894) swallows
the incompatible-profile error into `2>/dev/null` and prints "No
installed Nix packages ship .desktop files" with rc 0 — it silently
lies. Reproduced on the dev box (nix 2.36.0): one
`nix profile install nixpkgs#tk` flipped generation 49 and after that
list/install/remove/upgrade die. The two info fallbacks do NOT fail —
`nix-env -qaA` and the impure `import <nixpkgs>` still resolve through
the leftover channels profile — which is worse than failing: they
answer from a stale snapshot nixpm no longer updates. Determinate
Nix and current nix installers create v2 profiles from day one.

### Grounded fact: which nixpm command reads which nixpkgs source

| nixpm verb | underlying call | resolves via |
|---|---|---|
| search (index build) | `_nix_x search "$NIXPM_NIXPKGS" "^"` (line 332) | **flake registry** |
| info (primary) | `nix eval nixpkgs#…` | **flake registry** |
| install/remove/list/upgrade/preview | nix-env (613, 623, 631, 636, 697, 763, 768) | user **channel** |
| info fallbacks | `--impure --expr (import <nixpkgs>{})` (817-819); `nix-env -qaA` (844) | user **channel** |
| update (refresh) | `nix-channel --update` (644) | user **channel** |

A bare `nixpkgs` flake ref is indirect and floats: every invocation
re-resolves to the newest channels.nixos.org/nixpkgs-unstable tarball.
There is no snapshot unless you pin it. The search index is already
flake/registry-native, which is why backend (b) mostly moves install/
upgrade onto the source search already uses.

### Empirical basis on the dev box (2026-12-01, read-only probes; senior review + independent re-check)

- `readlink ~/.local/state/nix/profiles/profile` → `profile-49-link`
  (a link NAME; the backend is only visible after resolving:
  `/nix/store/…-profile` here, vs `…-user-environment` on v1 boxes).
- `nix profile list --json` → `{"version":3,"elements":{…}}`, 18
  elements: 17 with no `originalUrl` (installed via nix-env, converted
  by the first `nix profile install`), 1 flake element (`tk`,
  `attrPath: legacyPackages.x86_64-linux.tk`, `originalUrl:
  flake:nixpkgs`).
- `nix registry pin nixpkgs` writes a **tarball** lock entry
  (`{type:tarball,url:…nixexprs.tar.zst,rev,narHash,__final}`), not a
  github ref. Functionally as immutable; matches the shape already in
  the manifest.
- After a bare-nixpkgs pin, `nix registry pin nixpkgs/<branch>` and
  `nix flake metadata nixpkgs/<branch>` HARD FAIL ("don't know how to
  set branch/tag name of input …") — the bare entry shadows ref
  requests. On a clean registry the branch pin is fine.
- `nix profile upgrade --all --dry-run` prints decision lines on
  **stderr** (stdout empty):
  `upgrading 'legacyPackages.<system>.<pkg>' from flake '<old-ref>' to '<new-ref>'`
  — refs arrive as either `https://…/nixexprs.tar.zst?narHash=…` or
  `github:NixOS/nixpkgs/<rev>?narHash=…`. No versions in the line; an
  older pin still prints "upgrading", never "downgrading".
  Unupgradeable elements emit: `warning: Found package 'age', but it
  was not added from a flake, so it can't be checked for upgrades!`
  then rc 0. Measured ~25 s on this box, no whole-package-set eval.
- `nix profile upgrade nosuchpkg` → warnings, rc **0** (v1
  `nix-env -u nosuchpkg` exits 1). Indices are rejected outright:
  "no longer supports indices".
- `nix profile list` (text) = blank-line-separated blocks (`Name:`,
  `Flake attribute:`, `Original flake URL:`, `Locked flake URL:`,
  `Store paths:` space-separated) — no table, no index column.
- The reviewer used scratch registries under XDG_CONFIG_HOME; the real
  user registry still has zero entries (verified).

## R1 — backend detection: tri-state, version probe total

`_detect_backend()` runs AFTER the existing nix-presence preflight
(bin/nixpm:1156-1165) and before command dispatch — never before it,
or help/--version regress the no-nix guarantee from the last release
(tests/run.sh:116-120). Mechanism:

- **Tri-state classifier.** Resolve `$(_profile_dir)/profile` with
  `_realpath` (bin/nixpm:436). Resolved basename `*-user-environment`
  ⇒ v1; `*-profile` ⇒ v2; **everything else is UNKNOWN**, which
  covers all three failure shapes: no link at all; `_realpath`
  returning its input unchanged (all three strategies fail —
  bin/nixpm:436-441 — e.g. a missing parent component, the store dir
  itself gone, or a host without readlink/realpath/python3; a
  dangling link whose parent EXISTS resolves successfully and its
  `…-profile` basename then correctly classifies v2 — verified here:
  `readlink -f` of a dangling target in an existing dir returns the
  path, rc 0); and any target basename matching neither suffix.
- **UNKNOWN ⇒ version probe.** `nix --version`: parseable and
  ≥ 2.15 ⇒ v2; empty, unparseable, or call failure ⇒ v1. Rationale
  for not-reading-as-v1 (rev 2 N2 unchanged): it would make nixpm
  *create* v1 profiles on fresh boxes, which the next stray
  `nix profile install` flips and strands the user back in issue #13.
  Load-bearing consequence, stated because it protects the suite:
  tests/run.sh's nix shim (lines 40-43) prints nothing for
  `--version`, so every existing fixture (none has a profile link —
  `XDG_STATE_HOME` appears in the suite exactly once, line 21, an
  export every fixture inherits) lands on UNKNOWN → v1 and stays on
  the v1 code path. Assertion churn is real but bounded to four
  lines: tests/run.sh:148, :163, :174 and :193 assert "not one nix
  call at all" and will now see the version probe. Narrow exactly
  those four to backend calls, tolerating the `_nix_x` flag prefix
  (the subcommand is the first non-flag word, so do not anchor it to
  `nix `, and leave `flake` out of the alternation — `flakes` is a
  flag value in every `_nix_x` line):
  `grep -qE 'nix .* (profile|eval|search|path-info|registry)( |$)'`.
  Verified against the real log format on this box: matches
  `… flakes profile list --json` and `… flakes registry pin
  nixpkgs`, does not match `nix --version`. Run the four assertions
  once with a deliberately nix-touching case to confirm they still
  fail when they should — a guard that cannot fail is not a guard.
  Preserve them as the issue-#7 "refuse before touching nix" guards;
  never suppress the probe, never special-case the shim.
  Behavioural churn: zero. The "v1 correctness rests on the existing
  shimmed suite" guarantee depends on this branch defaulting to v1.
- R8 gives the nix shim `--version` support so the probe is
  testable: the shim cats `$TMP/nixver` when that file exists (and
  stays silent otherwise, keeping every default fixture on v1).
- Per-invocation, one decision, no config knob (D4). All v2 call
  sites go through `_nix_x` (bin/nixpm:176-179) — bare `nix profile`
  fails on this box with "experimental Nix feature 'nix-command' is
  disabled".

Acceptance (fixtures build real dirs under a temp XDG_STATE_HOME;
links point at dirs named `…-user-environment` / `…-profile`, so the
test exercises the same resolution the box does):
- v1-link fixture ⇒ shim logs nix-env calls, zero `nix profile`
- v2-link fixture ⇒ shim logs `nix profile …`, zero nix-env
- absent link + `$TMP/nixver` = "2.36" ⇒ v2; "2.14" ⇒ v1
- absent link, no nixver file (shim prints empty) ⇒ v1
- dangling link with a MISSING parent (`$TMP/gone/x-profile`) ⇒
  UNKNOWN ⇒ v1 with the default shim; a dangling target inside an
  existing dir ⇒ v2 — assert both (the second is the correct answer
  for a GC'd profile)
- detection performs no nix calls beyond the `--version` probe
- `readlink` and `realpath` added to tests/run.sh corebin farm
  (lines 30-33) — without them every CLI test dies under
  `set -euo pipefail` the moment dispatch shells out.

## R2 — refresh becomes pin, with ref validation

`_update_index()` (642) on v2 backend:
1. **One validation helper**, `_require_valid_nixpkgs_ref()`, called
   by EVERY v2 entry point — update, upgrade, install, search index
   build, info eval — not just `_update_index`. `NIXPM_NIXPKGS` must
   match `nixpkgs` or `nixpkgs/<ref>`; anything else (e.g. the channel
   name `nixos-24.05`, what `nix-channel --list` shows v1 users) dies
   before any nix call with "the v2 backend needs an indirect flake
   ref (nixpkgs or nixpkgs/<branch>), not a channel name" — so nix's
   own confusing "not an absolute path" never surfaces from any
   v2-capable command.
2. `_nix_x registry pin "$NIXPM_NIXPKGS"`. On pin failure matching
   the exact verified stderr substring
   `don't know how to set branch/tag name of input`:
   `_nix_x registry remove nixpkgs` guarded `|| true` (a failed
   remove must not abort under `set -euo pipefail` before the retry
   or the warning), retry the pin ONCE, print what happened —
   B2's ordering hazard: a previous bare-nixpkgs pin otherwise kills
   search, info, install and upgrade for branch-mode users.
3. Success → `_mark_channel_updated` (271-274) exactly as today.
   Offline pin failure: previous pin stays in place, warn, return
   non-zero; `cmd_upgrade`'s "continuing with the existing snapshot"
   path (757) reads sensibly when the snapshot is a pin.
v1 path stays byte-identical: `nix-channel --update` + flake-project
fallback.

Documented once, never filed as a bug: `nixpm upgrade` calls
`_update_index` unconditionally (757), so under v2 every upgrade
re-pins and invalidates the search index — `pacman -Syu` semantics.

Acceptance:
- v2 shim: `nixpm update` logs `registry pin nixpkgs`, ZERO
  nix-channel calls; marker file mtime moves.
- branch fixture: pin fails with the exact stderr substring ⇒ log
  shows `registry remove nixpkgs` then a second `registry pin
  nixpkgs/nixos-24.05`, plus a warning naming the fix; a fixture
  where the remove itself fails still reaches the retry and the
  warning.
- invalid ref: `NIXPM_NIXPKGS=nixos-24.05` ⇒ uniform die before ANY
  registry/nix call, from update AND from install (shim log empty for
  both — the fixture is v2 via a real `-profile` link, so no version
  probe is logged either).
- live on this v2 box (pin is the intended end state for it): after
  `nixpm update`, `nix registry list | grep '^user'` shows a tarball
  entry and `nix flake metadata nixpkgs --json | jq -e '.locked.rev'`
  is non-empty. Do NOT assert a `github:` entry or a
  `resolvedReference` key — neither exists.

## R3 — install / remove / list / list-derivations

All v2 profile reads go through `_nix_x profile list --json`
(`{"version":3,"elements":{key:{attrPath,originalUrl,storePaths}}}`).
**jq becomes a required dependency of the v2 backend**; on a v2 box
without jq die with exactly:
`nixpm: the v2 (nix profile) backend requires 'jq' — install it yourself: nix profile install nixpkgs#jq`
(`nixpm:` here stands for the tool's own error prefix — the shipped
binary prints `==> ` — the body after the prefix is verbatim)
(never a `nix-env` suggestion — that verb is broken on exactly the
boxes that print this, and `-iA` takes attribute paths, not
`flake#attr` refs). v1 keeps jq optional; the decision is made here,
not in implementation mood.

- `list`: element key + version via one shared helper
  `_basename_version`: the LAST dotted-number run in the basename of
  `storePaths[0]` (`tk-8.6.16-man` → `8.6.16` — not "trailing", the
  basename ends `-man`; `python3.13-vllm-0.32.0` → `0.32.0`, not
  `3.13`). Multi-output
  elements share the version across their outputs, so which path is
  picked does not change the displayed version.
  Display note (issue #18): the row shows a display name derived from
  `attrPath` (output-type prefix stripped, qualified parents kept), then
  `name`, then the element key; numeric index keys render `?`. The element
  key remains the identity used by remove/upgrade.
- `list-derivations`: `storePaths` arrays.
- `install`: `_nix_x profile install "${NIXPM_NIXPKGS}#${pkg}"`
  behind `_require_valid_nixpkgs_ref()`. Element keys/attrPaths are
  nix-derived — for dotted attrs (`python3Packages.requests`) the
  recorded name is NOT the string the user typed.
- `remove <input>`: resolve `<input>` to an element via JSON —
  exact key match, else an `attrPath` ending in `.<input>`; zero or
  several matches ⇒ print candidate keys and exit 1. Never string-
  equality the CLI arg against what nix stored.
- `install` over a pre-existing path element (the converted-profile
  case): probe `list --json` first; if an element with a matching
  element key or attrPath suffix has no `originalUrl`, warn that it has
  no flake source and that the flake version will collide with it,
  advising `nixpm remove <name> && nixpm install <name>`. Nix's
  duplicate-element behavior is now MEASURED (rev 6): the install
  fails with a file-conflict error and nothing is added, so any wording
  that claims a side-by-side add is wrong.

Acceptance: shimmed `profile list --json` fixture (multi-output
storePaths, dotted-attr element, path-only element) ⇒ correct
list/remove/derivations output; live v2 round-trip on this box:
`install hello` → `list` shows it with a version → `remove hello`
(by the key nix recorded, if it differs) → gone.

## R4 — upgrade + preview: additive, real output, owned tails

Diff hygiene: `_preview_updates` and `_upgrade_run` stay
BYTE-IDENTICAL. Add `_preview_updates_v2` and a v2 branch in
`cmd_upgrade`; the RAM-gate message is a per-backend parameter — the
v1 literals at 687 and 750 are not touched (suite greps at
tests/run.sh:107-108 and :121 stay green).

- Full upgrade (gated; v2 gate wording: "the full upgrade scan
  (re-fetches every flake-sourced entry)" — measured ~25 s, NOT a
  whole-set eval) → `_nix_x profile upgrade --all`.
- Preview v2: `_preview_updates_v2` runs `_nix_x profile upgrade
  --all --dry-run` with **stderr** captured to the work file
  (decision lines are on stderr; stdout is empty). The v2 preview IS
  gated — cost scales with element count and hits the network per
  entry — with its own gate message, "the upgrade preview
  (re-fetches every flake-sourced entry)", passed as the per-backend
  parameter; the v1 literal at 687 is neither reused nor edited.
- Summary lines: parse `upgrading '<attrPath>' from flake '<old>' to
  '<new>'`. Rev extraction, stated correctly: strip everything from
  `?narHash` on; for **tarball** refs the rev lives in the path
  segment BEFORE the basename (URL
  `…/nixpkgs-<version>.<rev>/nixexprs.tar.zst` — the basename is
  never the rev), split that segment on `.` and take the last part;
  for `github:` refs the last segment is the rev. Render
  `tk: <old12> -> <new12>`. NO version numbers, NO downgrade label
  (nix prints "upgrading" even for downgrades). Showing versions
  would pay for gate-class evals — not in this PR.
- Path elements apply to BOTH surfaces: `_preview_updates_v2` and
  the cmd_upgrade v2 branch each count elements without
  `originalUrl` from `list --json`; when non-zero the output ends
  with the labelled block "N packages have no flake source (nix-env
  import or a local path), so they cannot be checked for upgrades
  (reinstall: nixpm remove <name>, then nixpm install <name>)" — the
  wording names both causes because the manifest cannot tell them
  apart, and remove-then-install is safe (rev 6: the side-by-side
  install fails on file conflicts) — AND every
  blanket message is SUPPRESSED on v2 whenever any element lacks a
  flake source: no "All installed packages
  are already up to date." from the preview (the v1 line 717 stays
  byte-identical and unreachable on v2) and no "Everything is up to
  date." from upgrade. (rev 7, issue #16: with zero path elements a
  full run covered every element (the update preview's dry run, or
  upgrade's own --all scan), so on a full upgrade the
  v2 branches DO emit those two lines there — honest only in that
  case; see the Rev 7 addendum.)
  nix's per-element "not added from a flake"
  warnings are swallowed, not echoed raw.
- **v2 owns its summary tail** (this is what makes the additive
  constraint implementable): on a full upgrade (no package arguments)
  the cmd_upgrade v2 branch prints its own tail — "Upgrades applied:"
  block when non-empty, labelled path-element block when count > 0,
  "Everything is up to date." when count == 0 and nothing was applied
  (rev 7); a targeted upgrade prints the "Upgrades applied:" block for
  what it upgraded, but never the path-element block or the blanket
  line. Then it calls `_post_install_reload` and RETURNS before
  reaching lines 778-784, which stay byte-identical v1 code.
- Per-package: validate the selector against `list --json` (same
  matcher as R3 remove); reject pure-numeric args up front ("nix no
  longer supports indices"); no match ⇒ named error, rc 1. nix's
  rc-0-on-typo must never surface as "up to date".

Acceptance:
- mixed-profile fixture (path + flake elements) ⇒ BOTH the preview
  and the upgrade summary show rev transitions for flake elements,
  the labelled block for path elements, and NO blanket up-to-date
  line anywhere; both ref shapes (tarball URL, github) parse —
  fixture emits each once, and rendered revs are hashes, not
  `nixexprs.tar.zst`.
- preview under mi_small ⇒ the gate fires and the preview returns 0
  with the Low-RAM notice — v1 semantics: `_full_eval_gate` fails,
  `_preview_updates` returns 0 at 687-689, `cmd_update` therefore
  exits 0 — and zero `profile upgrade` calls in the shim log. Only
  `cmd_upgrade`'s gate exits 3; the preview never has, and v2's must
  not start to. Exercise `_preview_updates_v2` directly from the
  sourced-unit block — `_offer_update_preview` is behind `[[ -t 0 ]]`
  (674) and unreachable from a piped CLI test. Per-package upgrade
  stays ungated.
- `helo` typo selector ⇒ rc 1 + message.

## R5 — info fallbacks: skip BOTH on v2

v2 skips the middle fallback `--impure --expr '(import <nixpkgs>{})'`
(817-819) and the last-resort `nix-env -qaA` (844). Rationale (verified):
both still SUCCEED on v2 boxes by resolving through the leftover
channels profile — consulting a snapshot nixpm no longer updates and
returning wrong metadata silently. Under (b) the registry IS the
source: an eval miss is an honest "not found". RAM gate untouched.

Acceptance: v2 shim with failing eval ⇒ not-found message, zero
nix-env calls; v1 shim ⇒ both fallbacks still fire (unchanged
sequence).

## R6 — apps

`cmd_apps` enumeration under v2 comes from `storePaths` in
`list --json` (text mode space-separates multi-output paths and is
unparseable); restart-menu behavior is unchanged. Acceptance: same app
list as the v1 fixture, fed via JSON.

Display note (issue #18): the v2 scan still visits every store path of an
element, then dedupes by desktop id (first owner in payload order) and
renders one line per app as `name  id`, sorted by name, with the owning
package's display name appended when two ids share a short name. That
supersedes "the `.desktop` scan itself ... unchanged" above for v2 only;
the v1 scan keeps its 5-entry cap.

## R7 — generations / prune: verify, expected zero change

These read `$(_profile_dir)/profile-N-link` + closure sizes directly.
Scope: `_profile_dir` is XDG-state-only — root profiles and
`nix profile --profile` paths elsewhere are out of scope (Non-goals).
Acceptance: live run on this v2 box lists generations; `prune 1`
against a fixture generation removes only that link.

## R8 — tests, version, CI gate

- Shim farm additions (R1): `readlink`, `realpath`.
- Shims gain `profile` / `registry` subcommands; log lines match on
  subcommand (flag-prefix-safe per the `_nix_x` pitfall).
- nix shim answers `--version`: cats `$TMP/nixver` when present,
  silent otherwise (the default keeps every existing fixture on the
  v1 branch — R1).
- R1's probe appears in the shim log: EVERY "zero nix calls"
  assertion — the four F1 lines and every new one — is scoped to
  calls after the probe, or to backend subcommands only.
- Version bump **0.4.0** (v2 backend + changed upgrade summary is a
  minor bump) + CHANGELOG entry. The suite parses `NIXPM_VERSION` out of
  `bin/nixpm` and follows the bump without edits. The `9223372036854775807`
  value in the suite is the cgroup "unlimited" memory sentinel; the same
  number also appears as a numeric element key in the list fixtures. Neither
  is a version pin.
- CI-equivalent gate while greptile credits are out:
  `bash tests/run.sh` green offline + `shellcheck bin/nixpm
  tests/run.sh` + live v2 smokes on this box + senior GO.

## Non-goals

- v1→v2 profile migration (rollback advice stays in docs).
- Unpin UX (`nix registry remove` stays a manual escape hatch);
  switching `NIXPM_NIXPKGS` between `nixpkgs` and `nixpkgs/<branch>`
  on an existing box is supported only via the R2 remove-retry path
  or a manual remove first.
- Search-index coherence stamp.
- Profiles outside `$XDG_STATE_HOME/nix/profiles` (root,
  `--profile` custom paths).
- Version-numbered upgrade summaries (needs gate-class evals).

## Constraint (decides diffs)

v1 code paths literally unchanged — including the shared summary tail
(778-784), the preview up-to-date line (717), and the gate literals
(687, 750): the v2 branch prints its OWN tail and returns before
778-784. v2 is strictly additive behind R1 dispatch, every v2 call
through `_nix_x`, every v2 entry point behind
`_require_valid_nixpkgs_ref()`. On v2 boxes live v1 testing is
impossible, so v1 correctness rests on the existing shimmed suite —
which stays valid precisely because UNKNOWN + empty version probe
defaults those fixtures to v1 (R1). Any diff that touch-churns v1
lines is refused in review.

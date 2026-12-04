#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC1003,SC2015  # dynamic source, helper-only vars, backslash test strings, ck()'s A&&B||C idiom
# nixpm unit checks against the working-tree bin/nixpm — host-runnable, no
# network, no real nix touched: PATH shims log every nix call, a coreutils
# symlink farm provides a no-nix PATH, fake meminfo/cgroup files drive the
# RAM gate. `bash tests/run.sh` (also run by CI). Exit 0 = all green.
set -u
REPO="${REPO:-$(cd "$(dirname "$0")/.." && pwd)}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
TALLY="$TMP/tally"; : > "$TALLY"   # file-backed: subshells can't bump parent vars
step(){ echo "===== $1 ====="; }
ck(){ if [[ "$1" == "$2" ]]; then echo "  PASS: $3"; echo p >> "$TALLY"
      else echo "  FAIL: $3 — got [$1] want [$2]"; echo f >> "$TALLY"; fi }

NIXPM="$REPO/bin/nixpm"
H="$TMP/home"; mkdir -p "$H"
# Isolate every XDG dir so host caches/configs can never leak into a test.
export XDG_CONFIG_HOME="$H/.config" XDG_CACHE_HOME="$H/.cache"
export XDG_STATE_HOME="$H/.local/state" XDG_DATA_HOME="$H/.local/share"
export NIXPM_SEARCH_CACHE_DIR="$H/.cache/nixpm"
export NIXPM_MEMINFO_FILE="$TMP/mi" NIXPM_CGROUP_FILE="$TMP/none"
printf 'MemTotal:        8000000 kB\n' > "$TMP/mi"
printf 'MemTotal:        3000000 kB\n' > "$TMP/mi_small"
printf 'MemTotal:        8000000 kB\nMemAvailable:    3000000 kB\n' > "$TMP/mi_avail"

# no-nix PATH: symlink farm of the externals nixpm shells out to, minus nix.
mkdir -p "$TMP/corebin"
for t in cat date stat mktemp awk sed grep sort tr head tail sleep find \
         basename cut wc rm mv mkdir touch ln cp tee chmod sha256sum jq readlink; do
  ln -s "$(command -v "$t")" "$TMP/corebin/$t"
done
NONIXPATH="$TMP/corebin"
# same farm minus jq: v2 must die with the spec message, not raw jq noise.
NOJQPATH="$TMP/nojq"; mkdir -p "$NOJQPATH"
for f in "$TMP/corebin"/*; do [[ "${f##*/}" == jq ]] || ln -s "$f" "$NOJQPATH/${f##*/}"; done

# shims that log their invocations
mkdir -p "$TMP/shim"; : > "$TMP/log"
cat > "$TMP/shim/nix" <<EOF
#!/bin/bash
echo "nix \$*" >> "$TMP/log"
if [[ -n "\${NIXPM_TEST_PLIST:-}" && "\$*" == *"profile list --json"* ]]; then cat "\$NIXPM_TEST_PLIST"; exit 0; fi
if [[ "\$*" == *"--version"* && -n "\${NIXPM_TEST_NIX_VERSION:-}" ]]; then echo "nix (Nix) \$NIXPM_TEST_NIX_VERSION"; exit 0; fi
if [[ "\$*" == *"registry pin"* && -n "\${NIXPM_TEST_PIN_FAIL:-}" && -f "\$NIXPM_TEST_PIN_FAIL" ]]; then
  echo "error: don't know how to set branch/tag name of input 'nixpkgs' in mode 'tarball'" >&2
  exit 1
fi
if [[ "\$*" == *"registry remove"* && -n "\${NIXPM_TEST_PIN_FAIL:-}" ]]; then rm -f "\$NIXPM_TEST_PIN_FAIL"; fi
if [[ "\$*" == *"profile upgrade"* ]]; then
  if [[ -n "\${NIXPM_TEST_UPGRADE_FAIL:-}" ]]; then echo "error: upgrade dry run exploded" >&2; exit "\$NIXPM_TEST_UPGRADE_FAIL"; fi
  if [[ -n "\${NIXPM_TEST_UPGRADE_OUT:-}" ]]; then cat "\$NIXPM_TEST_UPGRADE_OUT" >&2; fi
  exit 0
fi
for a in "\$@"; do [[ "\$a" == "search" ]] && { printf '* libc\n  The aXb C library\n'; exit 0; }; done
exit 0
EOF
cat > "$TMP/shim/nix-env" <<EOF
#!/bin/bash
echo "nix-env \$*" >> "$TMP/log"
exit 0
EOF
cat > "$TMP/shim/nix-channel" <<EOF
#!/bin/bash
echo "nix-channel \$*" >> "$TMP/log"
exit 0
EOF
chmod +x "$TMP/shim"/*

# issue #13 default fixture: a real v1-shaped profile link (store basename
# ending -user-environment, the shape verified live) so backend detection
# answers v1 with ZERO nix calls — every zero-nix-call assertion below
# stays meaningful instead of accidentally passing on a probe.
mkdir -p "$TMP/store/pkgs-user-environment" "$XDG_STATE_HOME/nix/profiles"
ln -s "$TMP/store/pkgs-user-environment" "$XDG_STATE_HOME/nix/profiles/profile"

# ---------- sourced-helper units ----------
sed '$d' "$NIXPM" > "$TMP/helpers"
(
  source "$TMP/helpers"
  # sourcing bin/nixpm re-applied its `set -euo pipefail`; undo it or the
  # first expected-failure helper call silently ends this subshell.
  set +e +u; set +o pipefail 2>/dev/null
  C_B=; C_RST=

  step "R4 _ere_escape + ENVIRON awk"
  e="$(_ere_escape 'lib(foo')"; ck "$e" 'lib\(foo' "paren escaped"
  e="$(_ere_escape 'a.b')";     ck "$e" 'a\.b'     "dot escaped"
  e="$(_ere_escape $'a\\')";    ck "$e" 'a\\'      "lone trailing backslash doubled"
  ck "$(_ere_escape '')" '' "escaper empty stays empty"

  printf '* libc\n  The aXb C library\n* aXb-utils\n  Literal dots like a.b here\n' > "$TMP/idx"
  out="$(_search_cache_grep 'a.b' "$TMP/idx")"
  [[ "$out" == *"aXb-utils"* ]] && [[ "$out" != *"The aXb"* ]] \
    && ck ok ok "a.b matches literal-dot block only, not aXb" || ck "$out" "literal-only" "a.b fixture"
  out="$(_search_cache_grep 'LIBC' "$TMP/idx")"
  [[ "$out" == *libc* ]] && ck ok ok "uppercase query matches (tolower path)" || ck "$out" libc "case-fold query"
  out="$(_search_cache_grep 'lib' "$TMP/idx")"
  [[ "$out" == *libc* ]] && ck ok ok "plain query matches libc" || ck "$out" libc "plain query"
  out="$(_search_cache_grep 'lib(foo' "$TMP/idx" 2>"$TMP/awkerr")"
  ck "$out" "" "regex-metachar query: empty result, no match"
  [[ -s "$TMP/awkerr" ]] && ck "$(cat "$TMP/awkerr")" "clean" "no awk stderr (R4)" || ck ok ok "no awk stderr (R4)"
  _search_cache_grep '' "$TMP/idx" >/dev/null; rc=$?
  ck "$rc" 1 "empty query refused before awk"

  step "R3 _effective_mem_mb detection"
  m="$(NIXPM_MEMINFO_FILE=$TMP/mi _effective_mem_mb)"
  ck "$m" 7812 "MemTotal kB -> MB (no MemAvailable present)"
  m="$(NIXPM_MEMINFO_FILE=$TMP/mi_avail _effective_mem_mb)"
  ck "$m" 2929 "MemAvailable wins over MemTotal"
  printf '3221225472\n' > "$TMP/cg"
  m="$(NIXPM_CGROUP_FILE=$TMP/cg _effective_mem_mb)"
  ck "$m" 3072 "cgroup cap wins"
  printf 'max\n' > "$TMP/cg"
  m="$(NIXPM_CGROUP_FILE=$TMP/cg _effective_mem_mb)"
  ck "$m" 7812 "cgroup 'max' treated absent"
  printf '9223372036854775807\n' > "$TMP/cg"
  m="$(NIXPM_CGROUP_FILE=$TMP/cg _effective_mem_mb)"
  ck "$m" 7812 "v1 unlimited sentinel treated absent"
  m="$(NIXPM_MEMINFO_FILE=$TMP/missing _effective_mem_mb)"
  ck "$m" '' "unreadable meminfo prints nothing"

  step "R3 _full_eval_gate"
  ( NIXPM_MIN_INDEX_MEM_MB=6144 _full_eval_gate 'x' ) 2>/dev/null; ck "$?" 0 "big-enough passes"
  ( NIXPM_MIN_INDEX_MEM_MB=8192 _full_eval_gate 'x' ) > "$TMP/g.out" 2>&1; ck "$?" 1 "below-threshold refuses"
  grep -q 'NIXPM_MIN_INDEX_MEM_MB=0' "$TMP/g.out" && ck ok ok "refusal names the override" || ck miss ok "override hint"
  grep -q 'install <name>' "$TMP/g.out" && ck ok ok "search hint owned by gate" || ck miss ok "gate hint"
  ( NIXPM_MIN_INDEX_MEM_MB=8192 _full_eval_gate 'x' upgrade ) > "$TMP/g2.out" 2>&1
  grep -q 'upgrade <name>' "$TMP/g2.out" && ck ok ok "upgrade hint for upgrade op" || ck miss ok "upgrade hint"
  ( NIXPM_MEMINFO_FILE=$TMP/missing NIXPM_MIN_INDEX_MEM_MB=999999 _full_eval_gate 'x' ) 2>/dev/null
  ck "$?" 0 "unknown size never refuses"

  step "issue #13: _detect_backend link shapes"
  mkdir -p "$TMP/be/store" "$TMP/be/v1d" "$TMP/be/v2d" "$TMP/be/none" "$TMP/be/nest"
  mkdir -p "$TMP/be/store/pkgs-user-environment" "$TMP/be/store/hm-profile"
  ln -s "$TMP/be/store/pkgs-user-environment" "$TMP/be/v1d/profile"
  ln -s "$TMP/be/store/hm-profile" "$TMP/be/v2d/profile"
  ln -s profile-2-link "$TMP/be/nest/profile"
  ln -s "$TMP/be/store/hm-profile" "$TMP/be/nest/profile-2-link"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/v1d _detect_backend)" v1 "nix-env link -> v1"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/v2d _detect_backend)" v2 "nix profile link -> v2 (live shape)"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/nest _detect_backend)" v2 "nested relative chain resolved fully"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/none PATH=$TMP/shim:$PATH _detect_backend)" v1 "no link + silent nix -> v1, never guesses v2"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/none PATH=$TMP/shim:$PATH NIXPM_TEST_NIX_VERSION=2.31.0 _detect_backend)" v2 "no link + nix 2.31 -> v2 (fresh box not stranded)"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/none PATH=$TMP/shim:$PATH NIXPM_TEST_NIX_VERSION=2.14.1 _detect_backend)" v1 "no link + nix 2.14 -> v1"
  ck "$(NIXPM_PROFILE_DIR=$TMP/be/none PATH=$TMP/shim:$PATH NIXPM_TEST_NIX_VERSION=2.15.0 _detect_backend)" v2 "threshold edge: 2.15 -> v2"
  : > "$TMP/log"
  NIXPM_PROFILE_DIR=$TMP/be/none PATH=$TMP/shim:$PATH _detect_backend >/dev/null
  grep -qx 'nix --version' "$TMP/log" && ck ok ok "unknown shape probes plain nix --version (non-vacuous, no _nix_x flags)" || ck "$(cat "$TMP/log")" "nix --version" "probe line exact"

  step "R4 _preview_updates_v2: dry-run, renderer, failure, path block"
  mkdir -p "$TMP/upv2" "$TMP/upv2/xyz-profile"
  ln -s "$TMP/upv2/xyz-profile" "$TMP/upv2/profile"
  printf '%s\n' '{"version":1,"elements":{"3221225472":{"active":true,"name":null,"attrPath":"hello","storePaths":["/nix/store/aaaahellostorehash00000-hello-2.12.1"],"originalUrl":"github:NixOS/nixpkgs","inactive":false}}}' > "$TMP/up.clean"
  printf '%s\n' '{"version":1,"elements":{"1":{"active":true,"name":"p","attrPath":"p","storePaths":["/nix/store/xxxxpathstorehash00000-p-1.0"],"originalUrl":null,"inactive":false}}}' > "$TMP/up.path"
  # Captured real shape: nix 2.36 prints `from flake 'A' to 'B'` (the format
  # string in the binary is "upgrading '%s' from flake '%s' to '%s'"). The
  # tarball line keeps the pre-basename-rev shape for _v2_rev.
  printf "%s\n" \
    "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'github:NixOS/nixpkgs/b134951a7bd11ba7e1c34e30f3c4b295c3a2e2b0?narHash=sha256-aaa%3D' to 'github:NixOS/nixpkgs/c5553051abcd4e5f60718293a4b5c6d7e8f90123?narHash=sha256-bbb%3D'" \
    "upgrading 'legacyPackages.x86_64-linux.ghi' from flake 'https://example.org/nixpkgs-25.11pre.9f3c995fd7be05/nixexprs.tar.zst?narHash=sha256-ccc%3D' to 'https://example.org/nixpkgs-25.11pre.ab12cd34ef5600/nixexprs.tar.zst?narHash=sha256-ddd%3D'" \
    > "$TMP/up.out"
  pv(){ NIXPM_BACKEND=v2 NIXPM_PROFILE_DIR="$TMP/upv2" NIXPM_TEST_PLIST="$1" NIXPM_MIN_INDEX_MEM_MB=0 PATH="$TMP/shim:$NONIXPATH" _preview_updates_v2 2>&1; }
  : > "$TMP/log"
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.out" pv "$TMP/up.clean")"; rc=$?
  ck "$rc" 0 "preview rc=0"
  grep -q 'profile upgrade --all --dry-run' "$TMP/log" && ck ok ok "preview passes --all --dry-run (B1: profile not mutated)" || ck "$(cat "$TMP/log")" "dry-run" "dry-run flag"
  printf '%s' "$out" | grep -q 'hello: b134951a7bd1 -> c5553051abcd' && ck ok ok "summary renders from flake 'A' to 'B' (N1: the real nix format)" || ck "$out" "rendered-summary" "summary renderer"
  printf '%s' "$out" | grep -q 'ghi: 9f3c995fd7be -> ab12cd34ef56' && ck ok ok "tarball refs render the pre-basename rev" || ck "$out" "tarball-rev" "tarball rev render"
  printf '%s' "$out" | grep -q 'nixexprs.tar.zst' && ck "$out" "no-urls" "no raw URLs in summary" || ck ok ok "no raw URLs in summary"
  printf '%s' "$out" | grep -qi 'up to date' && ck "$out" "no-blanket" "no blanket up-to-date line on v2" || ck ok ok "no blanket up-to-date line on v2"
  : > "$TMP/log"
  out="$(NIXPM_TEST_UPGRADE_FAIL=7 pv "$TMP/up.clean")"; rc=$?
  ck "$rc" 7 "failed dry run returns nix's rc unchanged (H2: no silent set -e abort)"
  printf '%s' "$out" | grep -q 'dry run failed (exit 7)' && ck ok ok "dry-run failure warning carries nix's rc" || ck "$out" "warn" "dry-run failure warning"
  printf '%s' "$out" | grep -q 'no flake source' && ck "$out" "no-path-note" "flake-only failure must not print a 0-package path note (fails if the preview guard is dropped)" || ck ok ok "flake-only preview failure prints no path note"
  out="$(pv "$TMP/up.path")"
  printf '%s' "$out" | grep -q 'no flake source' && ck ok ok "path-element block fires (B3-i, both surfaces)" || ck "$out" "path-note" "path-element block"
  # issue #16: an empty summary file must never abort the renderer, and the
  # up-to-date line must be honest: emitted only when the dry run covered
  # every element (up.clean has none without originalUrl; up.path has one).
  : > "$TMP/up.empty"
  ( set -o pipefail; _v2_upgrade_summary "$TMP/up.empty" > "$TMP/rend.out" ); rc=$?
  ck "$rc" 0 "empty summary: renderer returns 0 under pipefail (returns 1 if the guard is removed)"
  [[ ! -s "$TMP/rend.out" ]] && ck ok ok "empty summary renders nothing" || ck "$(cat "$TMP/rend.out")" "quiet" "empty summary quiet"
  out="$( ( set -e; set -o pipefail; pv "$TMP/up.clean" ) 2>&1 )"; rc=$?
  ck "$rc" 0 "preview empty-success rc=0 under set -e + pipefail (base aborts at this assignment)"
  printf '%s' "$out" | grep -qi 'up to date' && ck ok ok "flake-only profile + no upgrades: up-to-date line" || ck "$out" "up-to-date" "empty preview message"
  out="$(pv "$TMP/up.path")"; rc=$?
  ck "$rc" 0 "preview empty-success rc=0 with path element"
  printf '%s' "$out" | grep -qi 'up to date' && ck "$out" "no-blanket" "no blanket line when elements went unchecked (fails if the npath gate is dropped)" || ck ok ok "no blanket line when elements went unchecked"
  printf '%s' "$out" | grep -q 'no flake source' && ck ok ok "path block stays the signal on an empty preview" || ck "$out" "path-note" "path note on empty preview"
  # two non-flake elements vs one flake element: the count must be 2, so the
  # assertion fails if the predicate is ever inverted (N7).
  printf '%s\n' '{"version":3,"elements":{"a":{"active":true,"priority":5,"storePaths":["/nix/store/xxxastorehash000000000-a-1.0"]},"c":{"active":true,"priority":5,"storePaths":["/nix/store/zzzcstorehash000000000-c-1.1"]},"b":{"active":true,"attrPath":"legacyPackages.x86_64-linux.b","originalUrl":"flake:nixpkgs","outputs":null,"priority":5,"storePaths":["/nix/store/yyybstorehash000000000-b-2.0"],"url":"https://example/nixexprs.tar.zst"}}}' > "$TMP/up.v3mix"
  out="$(NIXPM_BACKEND=v2 NIXPM_PROFILE_DIR="$TMP/upv2" NIXPM_TEST_PLIST="$TMP/up.v3mix" NIXPM_MIN_INDEX_MEM_MB=0 PATH="$TMP/shim:$NONIXPATH" _v2_path_element_count)"
  ck "$out" 2 "schema v3: the two elements without originalUrl count as non-flake (fails if the predicate is inverted)"

) 2>/dev/null

# ---------- CLI units ----------
run(){ PATH="$1" HOME="$H" "$BASH" "$NIXPM" "${@:2}" ; }

step "CLI: R1/R2 no-nix preflight"
srcver="$(sed -n 's/^readonly NIXPM_VERSION="\([^"]*\)"$/\1/p' "$NIXPM")"
[[ -n "$srcver" ]] || { echo "  FAIL: cannot parse NIXPM_VERSION from bin/nixpm"; echo f >> "$TALLY"; }
r="$(run "$NONIXPATH" --version 2>&1)"; rc=$?
ck "$rc|$r" "0|nixpm $srcver" "--version works with no nix and prints the source version (R1)"
r="$(run "$NONIXPATH" help 2>&1)"; rc=$?
ck "$rc" 0 "help works with no nix (R1)"
printf '%s' "$r" | grep -q '"info" refuse' && ck ok ok "help low-RAM note names info (#12 review)" || ck miss ok "help names info"
r="$(run "$NONIXPATH" install x 2>&1)"; rc=$?
printf '%s' "$r" | grep -qF '\n' && haslit=yes || haslit=no
ck "$rc/$haslit" "1/no" "install w/o nix: rc=1, no literal backslash-n (R2)"
printf '%s' "$r" | grep -q 'not installed' && printf '%s' "$r" | grep -q 'nixos.org' && ck ok ok "two-line pointer" || ck "$(printf '%s' "$r")" "pointer-lines" "pointer lines"
r="$(run "$NONIXPATH" frobnicate 2>&1)"; rc=$?
printf '%s' "$r" | grep -q 'Unknown command' && ck "$rc" 1 "unknown command beats nix error" || ck "$r" "unknown-msg" "unknown command msg"

step "CLI: R3 gate + R11 gate (shimmed nix, fake small mem)"
export NIXPM_MEMINFO_FILE="$TMP/mi_small"
r="$(run "$TMP/shim:$NONIXPATH" search hello 2>&1)"; rc=$?
ck "$rc" 3 "cold search on small mem: rc=3 (R3)"
grep -q 'search' "$TMP/log" && ck "$(cat "$TMP/log")" "no-search" "gate ran ZERO nix search (R3)" || ck ok ok "zero nix search calls"
grep -q 'Low-RAM' <<<"$r" && ck ok ok "low-RAM notice shown" || ck "$r" "notice" "notice text"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" upgrade 2>&1)"; rc=$?
ck "$rc" 3 "full upgrade on small mem: rc=3 (R11)"
grep -q 'nix-env' "$TMP/log" && ck "$(cat "$TMP/log")" "no-nix-env" "zero nix-env calls before refusal (R11)" || ck ok ok "zero nix-env -u calls"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "targeted upgrade stays ungated (R11)"
grep -q 'nix-env -u hello' "$TMP/log" && ck ok ok "targeted upgrade ran nix-env -u hello" || ck "$(cat "$TMP/log")" "nix-env -u hello" "targeted cmd"

step "CLI: R3 gate on info (#7, shimmed nix, fake small mem)"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" info hello 2>&1)"; rc=$?
ck "$rc" 3 "info on small mem: rc=3 (#7)"
grep -q 'nix' "$TMP/log" && ck "$(cat "$TMP/log")" "silent" "info refusal called nix anyway (#7)" || ck ok ok "info refusal ran ZERO nix calls (#7)"
grep -q 'Low-RAM' <<<"$r" && ck ok ok "info shows low-RAM notice" || ck "$r" "notice" "info notice text"
grep -q 'install <name>' <<<"$r" && ck ok ok "info refusal points at install-by-name" || ck "$r" "install-hint" "info hint points at install"

step "stale index served on low-RAM box (no rebuild, no eval)"
# Same small-mem box, but an index exists on disk (seeded on a bigger box,
# then crossed the TTL). Refusing entirely would make it unsearchable
# forever; serve it with a warning instead. TTL=0 forces stale.
mkdir -p "$NIXPM_SEARCH_CACHE_DIR"
printf '* libc\n  The aXb C library\n' > "$NIXPM_SEARCH_CACHE_DIR/nixpkgs-search"
: > "$TMP/log"
r="$(NIXPM_SEARCH_TTL=0 run "$TMP/shim:$NONIXPATH" search libc 2>&1)"; rc=$?
ck "$rc" 0 "stale index served: rc=0"
printf '%s' "$r" | grep -q 'libc' && ck ok ok "stale results still printed" || ck "$r" "libc" "stale results"
printf '%s' "$r" | grep -qi 'stale' && ck ok ok "staleness warned" || ck "$r" "stale-warn" "stale warning"
grep -q 'nix' "$TMP/log" && ck "$(cat "$TMP/log")" "silent" "stale path called nix anyway" || ck ok ok "stale path zero nix calls"
rm -f "$NIXPM_SEARCH_CACHE_DIR/nixpkgs-search"

step "--rebuild on low-RAM box refuses (rc=3), never substitutes stale"
# Senior probe: an explicit --rebuild must not be quietly answered with the
# stale index (that reported rc=0/1 as if the rebuild happened). It has to
# surface the gate refusal.
printf '* libc\n  The aXb C library\n' > "$NIXPM_SEARCH_CACHE_DIR/nixpkgs-search"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" search --rebuild libc 2>&1)"; rc=$?
ck "$rc" 3 "--rebuild gated on small mem: rc=3"
grep -q 'nix' "$TMP/log" && ck "$(cat "$TMP/log")" "silent" "--rebuild refusal called nix" || ck ok ok "--rebuild refusal zero nix calls"
printf '%s' "$r" | grep -q '^\* libc' && ck "$r" "no-stale-serve" "--rebuild served stale results" || ck ok ok "--rebuild refused rather than serving stale"
rm -f "$NIXPM_SEARCH_CACHE_DIR/nixpkgs-search"

step "CLI: warm index fast path + R4 through CLI"
unset NIXPM_SEARCH_TTL
export NIXPM_MEMINFO_FILE="$TMP/mi"
printf '* libc\n  The aXb C library\n* aXb-utils\n  Literal dots like a.b here\n' > "$NIXPM_SEARCH_CACHE_DIR/nixpkgs-search"
# Suite steps run within one second: whole-second mtimes would make the
# channel marker from the upgrade steps "strictly newer" than the seeded
# index. Backdate the marker so the index is legitimately fresh.
[[ -f "$NIXPM_SEARCH_CACHE_DIR/.last-update" ]] && touch -d '1 hour ago' "$NIXPM_SEARCH_CACHE_DIR/.last-update"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" search 'a.b' 2>&1)"; rc=$?
ck "$rc" 0 "warm search rc=0"
printf '%s' "$r" | grep -q 'aXb-utils' && ! printf '%s' "$r" | grep -q 'The aXb' && ck ok ok "warm grep honors literal dot" || ck "$r" "only-literal-block" "warm fixture"
r="$(run "$TMP/shim:$NONIXPATH" search 'lib(foo' 2>&1)"; rc=$?
ck "$rc" 1 "metachar query on warm index: rc=1"
grep -qi 'awk.*fatal\|invalid regexp' <<<"$r" && ck fatal miss "no awk fatal (R4)" || ck ok ok "no awk fatal"
[ -s "$TMP/log" ] && ck "nix called: $(cat "$TMP/log")" "silent" "warm path never calls nix" || ck ok ok "warm path never calls nix"

step "--rebuild forces a fresh index even when warm"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" search --rebuild libc 2>&1)"; rc=$?
ck "$rc" 0 "--rebuild rc=0"
grep -q 'nix .*search' "$TMP/log" && ck ok ok "--rebuild called nix search" || ck "$(cat "$TMP/log")" "search-call" "--rebuild forces eval"
printf '%s' "$r" | grep -q 'libc' && ck ok ok "--rebuild result served from new index" || ck "$r" "libc" "--rebuild result"

step "info runs ungated on a big machine (#7, positive control)"
: > "$TMP/log"
r="$(run "$TMP/shim:$NONIXPATH" info hello 2>&1)"; rc=$?
ck "$rc" 1 "big-mem info reaches not-found (gate passed, shims return empty)"
grep -q 'eval --json' "$TMP/log" && ck ok ok "big-mem info reached nix eval" || ck "$(cat "$TMP/log")" "nix-eval-call" "big-mem info reached nix"
grep -qi 'Low-RAM' <<<"$r" && ck "$r" "no-notice" "big-mem info showed a low-RAM notice" || ck ok ok "big-mem info never sees the gate"

step "R5 apps multi-output (shim)"
mkdir -p "$TMP/fakebin/share/applications"; : > "$TMP/fakebin/share/applications/geany.desktop"
cat > "$TMP/shim/nix-env" <<EOF
#!/bin/bash
if [[ "\${1:-}" == "-q" ]]; then echo "geany-4.4 bin=$TMP/fakebin;man=/nonexistent"; fi
exit 0
EOF
chmod +x "$TMP/shim/nix-env"
r="$(run "$TMP/shim:$NONIXPATH" apps 2>&1)"; rc=$?
printf '%s' "$r" | grep -q 'geany' && ck ok ok "multi-output geany found (R5)" || ck "$r" "geany" "apps output"

step "apps survives >5 desktop files (SIGPIPE guard)"
for i in 1 2 3 4 5 6 7; do : > "$TMP/fakebin/share/applications/app$i.desktop"; done
r="$(run "$TMP/shim:$NONIXPATH" apps 2>&1)"; rc=$?
ck "$rc" 0 "apps rc=0 with 7 desktop files"
n="$(printf '%s\n' "$r" | grep -c '^  .*\.desktop$')"
ck "$n" 5 "apps caps listing at 5 without dying"

step "issue #13: v2 backend CLI (real -profile link fixture)"
VP="$TMP/v2prof"; mkdir -p "$VP" "$TMP/v2store/xyz-profile"
ln -s "$TMP/v2store/xyz-profile" "$VP/profile"
cat > "$TMP/plist" <<'EOF'
{"version":1,"elements":{"9223372036854775807":{"active":true,"name":"hello","attrPath":"hello","storePaths":["/nix/store/aaaahellostorehash00000-hello-2.12.1"],"originalUrl":"github:NixOS/nixpkgs","inactive":false},"3221225472":{"active":true,"name":null,"attrPath":"neovim","storePaths":["/nix/store/bbbaenevimstorehash0000-neovim-0.10.0-bin","/nix/store/ccccineovimstorehash000-neovim-0.10.0-man"],"originalUrl":"github:NixOS/nixpkgs","inactive":false}}}
EOF
V2P="$TMP/shim:$NONIXPATH"
# Card watch item: prove every v2 step is free of BOTH nix-env and
# nix-channel calls, not only the one subcommand a specific assertion names.
v1calls() { grep -qE 'nix-env|nix-channel' "$TMP/log"; }
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" list 2>&1)"; rc=$?
ck "$rc" 0 "v2 list rc=0"
printf '%s' "$r" | grep -q hello && printf '%s' "$r" | grep -q neovim && ck ok ok "v2 list shows both elements" || ck "$r" "hello+neovim" "v2 list content"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 list makes ZERO nix-env/nix-channel calls" || ck ok ok "v2 list never calls nix-env or nix-channel"
grep -q 'profile list --json' "$TMP/log" && ck ok ok "v2 list reads nix profile list --json" || ck miss ok "profile list call logged"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello 2>&1)"; rc=$?
ck "$rc" 0 "v2 install rc=0"
grep -q 'profile install nixpkgs#hello' "$TMP/log" && ck ok ok "install -> nix profile install nixpkgs#hello" || ck "$(cat "$TMP/log")" "profile-install" "install call shape"
grep -q 'nix-env -iA' "$TMP/log" && ck called ok "install makes NO nix-env -iA call" || ck ok ok "no nix-env -iA on v2"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 install makes ZERO nix-env/nix-channel calls" || ck ok ok "no v1 calls on v2 install"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$TMP/shim:$NOJQPATH" list 2>&1)"; rc=$?
ck "$rc" 1 "jq missing: v2 list exits 1 (M1: die not swallowed by the subshell)"
printf '%s' "$r" | grep -q "nix profile install nixpkgs#jq" && ck ok ok "jq message names the fix verbatim" || ck "$r" "jq-msg" "jq message"
printf '%s' "$r" | grep -q 'command not found' && ck "$r" "no-raw-jq-error" "no raw 'jq: command not found' leak" || ck ok ok "no raw jq error"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" remove hello 2>&1)"; rc=$?
ck "$rc" 0 "v2 remove rc=0"
grep -q 'profile remove 9223372036854775807' "$TMP/log" && ck ok ok "remove resolves name to element key" || ck "$(cat "$TMP/log")" "profile-remove-key" "remove by element key"
grep -q 'nix-env -e' "$TMP/log" && ck called ok "remove makes NO nix-env -e call" || ck ok ok "no nix-env -e on v2"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 remove makes ZERO nix-env/nix-channel calls" || ck ok ok "no v1 calls on v2 remove"

: > "$TMP/log"; touch "$H/.cache/nixpm" 2>/dev/null || mkdir -p "$H/.cache/nixpm"
touch "$TMP/stamp"; sleep 1.1
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "v2 update rc=0"
grep -q 'registry pin nixpkgs' "$TMP/log" && ck ok ok "update -> nix registry pin nixpkgs" || ck "$(cat "$TMP/log")" "pin" "update pin call"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 update makes ZERO nix-env/nix-channel calls" || ck ok ok "zero nix-env/nix-channel on v2 update"
[[ "$H/.cache/nixpm/.last-update" -nt "$TMP/stamp" ]] && ck ok ok "marker mtime moved on v2 update" || ck missing ok "marker moved"

printf 'locked\n' > "$TMP/pf"; : > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_PIN_FAIL="$TMP/pf" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "branch-pin retry recovers (rc=0)"
[[ ! -f "$TMP/pf" ]] && ck ok ok "stale entry removed by retry" || ck present ok "pin-fail fixture consumed"
awk '/registry remove nixpkgs/{r=NR} /registry pin nixpkgs\/nixos-24\.05/{p=NR} END{exit !(r && p && p>r)}' "$TMP/log" \
  && ck ok ok "log: registry remove then SECOND pin of the branch ref" || ck "$(cat "$TMP/log")" "remove<pin" "retry ordering"
printf '%s' "$r" | grep -q 'stale locked entry' && ck ok ok "warning names what happened" || ck "$r" "warn" "retry warning"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixos-24.05 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "channel name on v2 update rc=1"
printf '%s' "$r" | grep -q 'indirect flake ref' && ck ok ok "die names the fix (indirect flake ref)" || ck "$r" "msg" "bad-ref message"
[[ ! -s "$TMP/log" ]] && ck ok ok "died before ANY nix call (no probe: -profile link fixture)" || ck "$(cat "$TMP/log")" "empty" "bad-ref log stays empty"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixos-24.05 run "$V2P" install hello 2>&1)"; rc=$?
ck "$rc" 1 "channel name on v2 install rc=1"
[[ ! -s "$TMP/log" ]] && ck ok ok "install also dies before any nix call" || ck "$(cat "$TMP/log")" "empty" "install bad-ref log empty"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "v2 targeted upgrade rc=0"
grep -q 'profile upgrade 9223372036854775807' "$TMP/log" && ck ok ok "upgrade by element key" || ck "$(cat "$TMP/log")" "profile-upgrade" "upgrade call shape"
grep -q 'nix-env -u' "$TMP/log" && ck called ok "targeted upgrade makes NO nix-env -u call" || ck ok ok "no nix-env -u on v2"
# T1 (review r2): a SUCCESSFUL targeted upgrade still prints the applied
# block — only the path-element block and the blanket line are full-run
# only. Pins the tail sentence in spec R4.
: > "$TMP/log"
printf '%s\n' "upgrading 'hello' from flake 'github:NixOS/nixpkgs/0123456789abcdef0123456789abcdef01234567' to 'github:NixOS/nixpkgs/fedcba9876543210fedcba9876543210fedcba98'" > "$TMP/up.targeted"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/up.targeted" run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "targeted upgrade with an upgrade rc=0"
printf '%s' "$r" | grep -q 'Upgrades applied:' && ck ok ok "targeted success prints the applied block (fails if the tail is gated on arg count)" || ck "$r" "applied-header" "targeted applied block"
printf '%s' "$r" | grep -q 'hello: 0123456789ab -> fedcba987654' && ck ok ok "targeted success renders its rev transition" || ck "$r" "rendered" "targeted rendered line"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 upgrade makes ZERO nix-env/nix-channel calls" || ck ok ok "no v1 calls on v2 upgrade"


# issue #16: upgrade-all must stay visible when the dry run finds nothing
# and when it fails. plist is flake-only (npath=0, blanket honest);
# plist.mixed adds one path element (npath=1, blanket suppressed).
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "upgrade-all with nothing to do rc=0"
grep -q 'profile upgrade --all' "$TMP/log" && ck ok ok "upgrade-all calls nix profile upgrade --all" || ck "$(cat "$TMP/log")" "upgrade --all" "upgrade-all call shape"
printf '%s' "$r" | grep -qi 'up to date' && ck ok ok "upgrade-all says so when there is nothing to do (fails if the blanket elif is removed)" || ck "$r" "up-to-date" "upgrade-all empty message"
printf '%s\n' '{"version":1,"elements":{"7":{"active":true,"name":"p","attrPath":"p","storePaths":["/nix/store/aaaapathstorehash000000-p-1.0"],"originalUrl":null,"inactive":false},"9":{"active":true,"name":"hello","attrPath":"hello","storePaths":["/nix/store/aaaahellostorehash00000-hello-2.12.1"],"originalUrl":"github:NixOS/nixpkgs","inactive":false}}}' > "$TMP/plist.mixed"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist.mixed" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "upgrade-all empty on mixed profile rc=0"
printf '%s' "$r" | grep -qi 'up to date' && ck "$r" "no-blanket" "mixed profile: no blanket line (nix skipped path elements)" || ck ok ok "mixed profile: no blanket line"
printf '%s' "$r" | grep -q 'no flake source' && ck ok ok "mixed profile keeps the path block after an empty run" || ck "$r" "path-note" "mixed path block"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist.mixed" NIXPM_TEST_UPGRADE_FAIL=7 NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 7 "upgrade-all failure rc=nix's rc (7), not a generic 1"
printf '%s' "$r" | grep -q 'upgrade failed (exit 7)' && ck ok ok "upgrade-all failure is reported with nix's rc, never silent (issue #16)" || ck "$r" "warn" "upgrade-all failure warning"
printf '%s' "$r" | grep -q 'no flake source' && ck ok ok "path note survives the failure path" || ck "$r" "path-note" "path note after failure"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_FAIL=7 NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 7 "flake-only upgrade-all failure rc=7"
printf '%s' "$r" | grep -q 'no flake source' && ck "$r" "no-0-note" "flake-only upgrade-all failure must not print a 0-package path note (fails if the -gt 0 guard is dropped)" || ck ok ok "flake-only upgrade-all failure prints no path note"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "targeted upgrade with nothing to do rc=0"
printf '%s' "$r" | grep -qi 'up to date' && ck "$r" "no-targeted-blanket" "targeted empty upgrade prints no blanket line (rev 7: full-run only)" || ck ok ok "targeted empty upgrade prints no blanket line"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist.mixed" run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "targeted upgrade on a mixed profile rc=0"
printf '%s' "$r" | grep -q 'no flake source' && ck "$r" "no-targeted-path-note" "targeted upgrade never prints the path block (fails if the arg-count guard on the path tail is dropped)" || ck ok ok "targeted upgrade never prints the path block"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_FAIL=7 run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 7 "targeted upgrade failure rc=nix's rc (7)"
printf '%s' "$r" | grep -q "upgrade failed (exit 7).*hello" && ck ok ok "targeted failure names the package and the rc" || ck "$r" "warn-pkg" "targeted failure warning"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" info nosuchpkg 2>&1)"; rc=$?
ck "$rc" 1 "v2 info missing pkg rc=1"
ck "$(grep -c 'eval' "$TMP/log")" 1 "v2 info tries EXACTLY ONE eval (channel fallback skipped)"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 info makes ZERO nix-env/nix-channel calls" || ck ok ok "no nix-env last resort on v2"

# Live-verified current schema: elements keyed by NAME with only
# {active,priority,storePaths} — no name/attrPath/originalUrl fields.
VP3="$TMP/v3prof"; mkdir -p "$VP3" "$TMP/v3store/xyz-profile"
ln -s "$TMP/v3store/xyz-profile" "$VP3/profile"
cat > "$TMP/plist3" <<'EOF'
{"version":3,"elements":{"hello":{"active":true,"priority":5,"storePaths":["/nix/store/aaaahellostorehash00000-hello-2.12.1"]},"neovim":{"active":true,"priority":5,"storePaths":["/nix/store/bbbaenevimstorehash0000-neovim-0.10.0-bin"]}}}
EOF
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP3" NIXPM_TEST_PLIST="$TMP/plist3" run "$V2P" list 2>&1)"; rc=$?
ck "$rc" 0 "schema-v3 list rc=0"
printf '%s' "$r" | grep -q hello && printf '%s' "$r" | grep -q neovim && ck ok ok "schema-v3 names come from element keys" || ck "$r" "hello+neovim" "schema-v3 names"
printf '%s' "$r" | grep -q '/nix/store/' && ck "$r" "no-store-path-leak" "schema-v3 list keeps the store path out of the name column" || ck ok ok "schema-v3 list columns do not shift (no store path in the name column)"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "schema-v3 list makes ZERO nix-env/nix-channel calls" || ck ok ok "no v1 calls on schema-v3 list"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP3" NIXPM_TEST_PLIST="$TMP/plist3" run "$V2P" remove neovim 2>&1)"; rc=$?
ck "$rc" 0 "schema-v3 remove rc=0"
grep -q 'profile remove neovim' "$TMP/log" && ck ok ok "schema-v3 remove uses the string key" || ck "$(cat "$TMP/log")" "profile-remove-neovim" "schema-v3 remove key"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "schema-v3 remove makes ZERO nix-env/nix-channel calls" || ck ok ok "no v1 calls on schema-v3 remove"

step "R6 --no-restart both spellings"
cat > "$TMP/shim/nix-env" <<EOF
#!/bin/bash
echo "nix-env \$*" >> "$TMP/log"
exit 0
EOF
chmod +x "$TMP/shim/nix-env"
: > "$TMP/log"
run "$TMP/shim:$NONIXPATH" install hello --no-restart >"$TMP/i1" 2>&1
grep -q -- '--no-restart' "$TMP/log" && ck "$(cat "$TMP/log")" "stripped" "flag leaked into pkg args" || ck ok ok "install hello --no-restart: flag stripped"
grep -q 'hello' "$TMP/log" && ck ok ok "install ran with hello" || ck "$(cat "$TMP/log")" "install-cmd" "install cmd logged"
: > "$TMP/log"
run "$TMP/shim:$NONIXPATH" install --no-restart hello >"$TMP/i2" 2>&1
grep -q -- '--no-restart' "$TMP/log" && ck "$(cat "$TMP/log")" "stripped" "pre-spelling flag leaked" || ck ok ok "install --no-restart hello: flag stripped"

# ---------- installer units (scripts/install.sh; shimmed curl, no network) ----------
# Issues #8 and #9: the installer must fetch the release assets, stage the
# payload to a temp file inside DESTDIR, and verify SHA256SUMS before it can
# land on PATH. The shim curl answers only the two release-asset URLs.
step "installer: stages and checksum-verifies the release asset (#8, #9)"
mkdir -p "$TMP/rel"
printf '#!/bin/bash\necho payload\n' > "$TMP/rel/payload"
sha256sum "$TMP/rel/payload" | awk '{print $1 "  nixpm"}' > "$TMP/rel/sums"
cat > "$TMP/shim/curl" <<EOF
#!/bin/bash
# Fake the release endpoints: the URL picks the fixture, -o the destination.
out=""; url=""; pending=0
for a in "\$@"; do
  if [[ \$pending -eq 1 ]]; then out="\$a"; pending=0; continue; fi
  if [[ "\$a" == "-o" ]]; then pending=1; continue; fi
  [[ "\$a" == https:* ]] && url="\$a"
done
echo "\$url" >> "$TMP/curllog"
case "\$url" in
  */releases/latest) printf 'Location: https://github.com/strtPath/nixpm/releases/tag/v0.0.0-test\r\n' ;;
  */nixpm)      cp "$TMP/rel/payload" "\$out" ;;
  */SHA256SUMS) cp "$TMP/rel/sums" "\$out" ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$TMP/shim/curl"
runinstall(){ PATH="$TMP/shim:$TMP/corebin" PREFIX="$TMP/pfx" "$BASH" "$REPO/scripts/install.sh" >"$TMP/ins.out" 2>&1; }

: > "$TMP/curllog"
runinstall; rc=$?
ck "$rc" 0 "install rc=0"
grep -qF '/releases/download/v0.0.0-test/nixpm' "$TMP/curllog" \
  && grep -qF '/releases/download/v0.0.0-test/SHA256SUMS' "$TMP/curllog" \
  && ck ok ok "both assets fetched from one resolved tag" || ck "$(cat "$TMP/curllog")" "tagged-urls" "tagged assets"
[[ "$(grep -c '/releases/latest$' "$TMP/curllog")" == 1 ]] && ck ok ok "tag resolved exactly once" || ck "$(cat "$TMP/curllog")" "one-resolution" "single resolution"
grep -q 'raw.githubusercontent' "$TMP/curllog" && ck "$(cat "$TMP/curllog")" "no-main-head" "no fetch from main head" || ck ok ok "no fetch from main head"
cmp -s "$TMP/rel/payload" "$TMP/pfx/bin/nixpm" && ck ok ok "installed bytes match release payload" || ck miss ok "payload bytes"
[[ "$(find "$TMP/pfx/bin" -name '.nixpm-install.*' | wc -l)" == 0 ]] && ck ok ok "staging dir cleaned" || ck leftovers clean "staging cleaned"

step "installer refuses a payload that fails SHA256SUMS, leaves nothing"
printf '#!/bin/bash\necho tampered\n' > "$TMP/rel/payload"
rm -rf "$TMP/pfx"
runinstall; rc=$?
[[ $rc -ne 0 ]] && ck nonzero nonzero "tampered payload refused (rc=$rc)" || ck "$rc" "nonzero" "tamper refused"
[[ ! -e "$TMP/pfx/bin/nixpm" ]] && ck ok ok "nothing on PATH after refusal" || ck present absent "no partial install"
[[ "$(find "$TMP/pfx/bin" -name '.nixpm-install.*' | wc -l)" == 0 ]] && ck ok ok "staging cleaned after refusal" || ck leftovers clean "staging cleaned after refusal"

step "installer checksum paths: shasum fallback, and neither tool refuses"
# Greptile #2: sha256sum is always present in the farm, so the shasum branch
# (macOS) and the no-tool refusal never ran. nosum is the farm minus
# sha256sum; the shasum shim delegates to the real host tool by absolute
# path so only install.sh's branch selection changes.
mkdir -p "$TMP/nosum"
for l in "$TMP/corebin"/*; do
  [[ "${l##*/}" == sha256sum ]] || ln -s "$l" "$TMP/nosum/"
done
printf '#!/bin/bash\necho payload\n' > "$TMP/rel/payload"
cat > "$TMP/shim/shasum" <<EOF
#!/bin/bash
[[ "\${1:-}" == "-a" ]] && shift 2
exec "$(command -v sha256sum)" "\$@"
EOF
chmod +x "$TMP/shim/shasum"
rm -rf "$TMP/pfx"
PATH="$TMP/shim:$TMP/nosum" PREFIX="$TMP/pfx" "$BASH" "$REPO/scripts/install.sh" >"$TMP/i2.out" 2>&1; rc=$?
ck "$rc" 0 "shasum fallback installs (rc=$rc)"
cmp -s "$TMP/rel/payload" "$TMP/pfx/bin/nixpm" && ck ok ok "shasum path bytes match" || ck miss ok "shasum bytes"
rm -f "$TMP/shim/shasum"
rm -rf "$TMP/pfx"
PATH="$TMP/shim:$TMP/nosum" PREFIX="$TMP/pfx" "$BASH" "$REPO/scripts/install.sh" >"$TMP/i3.out" 2>&1; rc=$?
[[ $rc -ne 0 ]] && ck nonzero nonzero "no checksum tool refuses (rc=$rc)" || ck "$rc" "nonzero" "no-tool refusal"
grep -qi 'refusing' "$TMP/i3.out" && ck ok ok "refusal explains itself" || ck "$(cat "$TMP/i3.out")" "refusal-msg" "refusal message"
[[ ! -e "$TMP/pfx/bin/nixpm" ]] && ck ok ok "nothing installed without a checksum tool" || ck present absent "no-tool partial"

step "R10 bash guard present"
grep -q 'requires bash >= 4' "$NIXPM" && ck ok ok "startup guard present" || ck miss ok "guard"

pass=$(grep -c '^p$' "$TALLY" || true); fail=$(grep -c '^f$' "$TALLY" || true)
echo; echo "RESULT: $pass pass, $fail fail"
[[ $fail -eq 0 ]]

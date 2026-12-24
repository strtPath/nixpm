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
      else echo "  FAIL: $3 — got [$1] want [$2]"; echo f >> "$TALLY"; fi; }
ckf(){ if cmp -s "$1" "$2"; then echo "  PASS: $3"; echo p >> "$TALLY"
      else echo "  FAIL: $3 — file mismatch"; echo "    got:"; sed 's/^/      /' "$1"
           echo "    want:"; sed 's/^/      /' "$2"; echo f >> "$TALLY"; fi; }

NIXPM="$REPO/bin/nixpm"
H="$TMP/home"; mkdir -p "$H"
# Isolate every XDG dir so host caches/configs can never leak into a test.
export XDG_CONFIG_HOME="$H/.config" XDG_CACHE_HOME="$H/.cache"
export XDG_STATE_HOME="$H/.local/state" XDG_DATA_HOME="$H/.local/share"
export NIXPM_SEARCH_CACHE_DIR="$H/.cache/nixpm"
# The unfree knob must start from a known state no matter what the host
# shell exports; each fixture below opts in explicitly.
unset NIXPM_ALLOW_UNFREE NIXPKGS_ALLOW_UNFREE NIXPM_UPGRADE_TICK_SECS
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
echo "env NIXPKGS_ALLOW_UNFREE=\${NIXPKGS_ALLOW_UNFREE-<unset>}" >> "$TMP/log"
if [[ -n "\${NIXPM_TEST_PLIST_FAIL:-}" && "\$*" == *"profile list --json"* ]]; then
  echo "error: simulated profile list failure" >&2; exit 1
fi
if [[ -n "\${NIXPM_TEST_PLIST:-}" && "\$*" == *"profile list --json"* ]]; then cat "\$NIXPM_TEST_PLIST"; exit 0; fi
if [[ "\$*" == *"--version"* && -n "\${NIXPM_TEST_NIX_VERSION:-}" ]]; then echo "nix (Nix) \$NIXPM_TEST_NIX_VERSION"; exit 0; fi
if [[ -n "\${NIXPM_TEST_REGISTRY_LIST_FAIL_ON:-}" && "\$*" == *"registry list"* ]]; then
  c="\${NIXPM_TEST_REGISTRY_LIST_COUNT:-$TMP/reglist.count}"
  n=0; [[ -f "\$c" ]] && n="\$(cat "\$c")"
  n=\$((n + 1)); printf '%s\\n' "\$n" > "\$c"
  if [[ "\$n" -eq "\$NIXPM_TEST_REGISTRY_LIST_FAIL_ON" ]]; then
    echo "error: simulated registry read failure" >&2
    exit 1
  fi
fi
if [[ -n "\${NIXPM_TEST_REGISTRY:-}" && "\$*" == *"registry list"* ]]; then cat "\$NIXPM_TEST_REGISTRY"; exit 0; fi
if [[ -n "\${NIXPM_TEST_REGISTRY_LIST_FAIL:-}" && "\$*" == *"registry list"* ]]; then
  echo "error: simulated registry read failure" >&2
  exit 1
fi
if [[ -n "\${NIXPM_TEST_PIN_CLOBBER_ANY:-}" && "\$*" == *"registry pin"* ]]; then
  printf 'MUTATED BY NIX\\n' > "\${XDG_CONFIG_HOME:-\$HOME/.config}/nix/registry.json"
fi
if [[ -n "\${NIXPM_TEST_PIN_HARD_FAIL:-}" && "\$*" == *"registry pin"* ]]; then
  [[ -n "\${NIXPM_TEST_PIN_CLOBBER:-}" ]] && printf 'MUTATED BY NIX\\n' > "\${XDG_CONFIG_HOME:-\$HOME/.config}/nix/registry.json"
  echo "error: simulated network failure" >&2
  exit 1
fi
if [[ -n "\${NIXPM_TEST_PIN_FAIL_ALWAYS:-}" && "\$*" == *"registry pin"* ]]; then
  [[ -n "\${NIXPM_TEST_PIN_CLOBBER:-}" ]] && printf 'MUTATED BY NIX\\n' > "\${XDG_CONFIG_HOME:-\$HOME/.config}/nix/registry.json"
  echo "error: don't know how to set branch/tag name of input 'nixpkgs' in mode 'tarball'" >&2
  exit 1
fi
if [[ "\$*" == *"registry pin"* && -n "\${NIXPM_TEST_PIN_FAIL:-}" && -f "\$NIXPM_TEST_PIN_FAIL" ]]; then
  echo "error: don't know how to set branch/tag name of input 'nixpkgs' in mode 'tarball'" >&2
  exit 1
fi
if [[ "\$*" == *"eval --raw"* && -n "\${NIXPM_TEST_VERSIONS:-}" ]]; then
  tok="\${*: -1}"
  if [[ "\$tok" != *#*.*.version ]]; then
    echo "shim: unexpected eval token '\$tok'" >&2
    exit 64
  fi
  if [[ -n "\${NIXPM_TEST_VERSION_FAIL:-}" ]]; then
    echo "error: attribute 'version' missing" >&2
    exit 1
  fi
  attr="\${tok#*#}"; attr="\${attr%.version}"; key="\${attr##*.}"
  col=2; [[ "\$tok" == *new* ]] && col=3
  awk -v k="\$key" -v c="\$col" '\$1==k {print \$c; f=1} END{exit !f}' "\$NIXPM_TEST_VERSIONS"
  exit 0
fi
if [[ "\$*" == *"registry remove"* && -n "\${NIXPM_TEST_PIN_FAIL:-}" ]]; then rm -f "\$NIXPM_TEST_PIN_FAIL"; fi
if [[ "\$*" == *"registry remove"* ]]; then
  [[ -n "\${NIXPM_TEST_REMOVE_CLOBBER:-}" ]] && printf 'MUTATED BY NIX\\n' > "\${XDG_CONFIG_HOME:-\$HOME/.config}/nix/registry.json"
  if [[ -n "\${NIXPM_TEST_REMOVE_FAIL_BASE:-}" && "\${*: -2}" == "remove nixpkgs" ]]; then
    echo "error: simulated remove failure" >&2
    exit 1
  fi
  if [[ -n "\${NIXPM_TEST_REMOVE_FAIL_EXACT:-}" && "\${*: -2}" != "remove nixpkgs" ]]; then
    echo "error: simulated remove failure" >&2
    exit 1
  fi
fi
if [[ "\$*" == *"profile upgrade"* ]]; then
  slp="\${NIXPM_TEST_UPGRADE_SLEEP:-0}"
  case "\$slp" in ''|*[!0-9]*) slp=0 ;; esac
  if [[ "\$slp" != 0 ]]; then sleep "\$slp"; fi
  if [[ -n "\${NIXPM_TEST_UPGRADE_STDOUT:-}" ]]; then echo "\$NIXPM_TEST_UPGRADE_STDOUT"; fi
  if [[ -n "\${NIXPM_TEST_UPGRADE_FAIL:-}" ]]; then
    if [[ -n "\${NIXPM_TEST_UPGRADE_FAIL_OUT:-}" ]]; then cat "\$NIXPM_TEST_UPGRADE_FAIL_OUT" >&2; else echo "error: upgrade dry run exploded" >&2; fi
    exit "\$NIXPM_TEST_UPGRADE_FAIL"
  fi
  if [[ -n "\${NIXPM_TEST_UPGRADE_OUT:-}" ]]; then cat "\$NIXPM_TEST_UPGRADE_OUT" >&2; fi
  exit 0
fi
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
if [[ -n "\${NIXPM_TEST_CHANNEL_FAIL:-}" ]]; then echo "error: simulated channel failure" >&2; exit 1; fi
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
  ck "$m" 7812 "MemTotal kB -> MiB (no MemAvailable present)"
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
  grep -qE 'found [0-9]+MiB' "$TMP/g.out" && ck ok ok "refusal reports MiB, not MB" || ck "$(cat "$TMP/g.out")" mib "MiB wording"
  grep -qE 'needs ~[0-9]+GiB' "$TMP/g.out" && ck ok ok "requirement is labelled GiB, not GB" || ck "$(cat "$TMP/g.out")" gib "GiB wording"
  # need=7000 is not a multiple of 1024: ceil is 7, floor is 6, a 2048 divisor
  # is 3 and a hardcoded number is 99. Pin the value, not just the label.
  printf 'MemTotal: 6000000 kB\n' > "$TMP/mi_odd"   # 5859 MiB
  ( NIXPM_MIN_INDEX_MEM_MB=7000 NIXPM_MEMINFO_FILE="$TMP/mi_odd" _full_eval_gate 'x' ) > "$TMP/g3.out" 2>&1
  grep -qxF '==> Low-RAM mode: x needs ~7GiB of memory (found 5859MiB) and can freeze this machine.' "$TMP/g3.out" \
    && ck ok ok "requirement is ceil(need/1024), not floor, a divisor slip or a constant" \
    || ck "$(cat "$TMP/g3.out")" ceil "requirement value"
  ( NIXPM_MIN_INDEX_MEM_MB=6144 NIXPM_MEMINFO_FILE="$TMP/mi_odd" _full_eval_gate 'x' ) > "$TMP/g4.out" 2>&1
  grep -qF 'needs ~6GiB of memory (found 5859MiB)' "$TMP/g4.out" \
    && ck ok ok "6144 MiB is ~6GiB (kills +1024, /1024+1 and decimal-divisor spellings)" \
    || ck "$(cat "$TMP/g4.out")" ceil-boundary "ceil boundary"
  # A single sample cannot separate ceil(need/1024) from (need+b)/1024 for
  # an arbitrary b. r=0 and r=1 already pin it: r=0 (need=6144) passes only
  # b in [0,1023], r=1 (need=6145) only b in [1023,2046], so the two meet at
  # b=1023 alone. r=0 is the only row that kills b=1024 (the +1024 nudge);
  # r=1 the only one that kills b in [512,1022]. r=512/r=1023 are cheap
  # extra samples; the discrimination rests on r=0 and r=1.
  # Oracle: smallest k with k*1024 >= need, by a loop, not the +1023 trick.
  printf 'MemTotal: 1024000 kB\n' > "$TMP/mi_low"
  bad=""
  for r in 0 1 512 1023; do
    need=$((6144 + r)); k=0
    while (( k * 1024 < need )); do k=$((k + 1)); done
    out="$(NIXPM_MIN_INDEX_MEM_MB="$need" NIXPM_MEMINFO_FILE="$TMP/mi_low" _full_eval_gate 'x' 2>&1)"
    printf '%s\n' "$out" | grep -q "needs ~${k}GiB of memory" || bad="${bad:+$bad }r=${r}(want ${k})"
  done
  ck "$bad" "" "ceil pinned at residues 0/1/512/1023 (independent oracle)"
  grep -q 'install <name>' "$TMP/g.out" && ck ok ok "search hint owned by gate" || ck miss ok "gate hint"
  ( NIXPM_MIN_INDEX_MEM_MB=8192 _full_eval_gate 'x' upgrade ) > "$TMP/g2.out" 2>&1
  grep -q 'upgrade <name>' "$TMP/g2.out" && ck ok ok "upgrade hint for upgrade op" || ck miss ok "upgrade hint"
  ( NIXPM_MIN_INDEX_MEM_MB=8192 NIXPM_MEMINFO_FILE="$TMP/mi" _full_eval_gate 'x' ) > "$TMP/g5.out" 2> "$TMP/g5.err"
  ck "$(wc -c < "$TMP/g5.out" | tr -d ' ')" 0 "gate refusal writes nothing to stdout (never lands in a redirected result)"
  grep -q 'Low-RAM mode' "$TMP/g5.err" && ck ok ok "gate refusal lands on stderr" || ck "$(cat "$TMP/g5.err")" gate-stderr "gate stderr"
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
  # versions: equal rows disappear; a snapshot-only refresh gets one line
  printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" "upgrading 'legacyPackages.x86_64-linux.ghi' from flake 'https://example/old' to 'https://example/new'" > "$TMP/up.mix"
  printf 'hello 1.3.2 1.3.2\nghi 2.0.0 2.0.0\n' > "$TMP/vers.same"
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.mix" NIXPM_TEST_VERSIONS="$TMP/vers.same" pv "$TMP/up.clean")"; rc=$?
  ck "$rc" 0 "all-same-version preview rc=0"
  printf '%s' "$out" | grep -q '2 installed package(s) will be rebuilt with no version change' && ck ok ok "snapshot-only refresh collapses to one line" || ck "$out" "snapshot-line" "snapshot-only line"
  printf '%s' "$out" | grep -qE 'hello:|ghi:' && ck "$out" "no-rows" "same-version rows suppressed" || ck ok ok "same-version rows suppressed"
  printf 'hello 1.3.2 1.4.0\nghi 2.0.0 2.0.0\n' > "$TMP/vers.mix"
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.mix" NIXPM_TEST_VERSIONS="$TMP/vers.mix" pv "$TMP/up.clean")"
  printf '%s' "$out" | grep -q 'hello: 1.3.2 -> 1.4.0' && ck ok ok "changed version renders" || ck "$out" "changed" "changed version row"
  printf '%s' "$out" | grep -q 'ghi:' && ck "$out" "ghi-leak" "unchanged row suppressed" || ck ok ok "unchanged row suppressed"
  printf '%s' "$out" | grep -q '1 more package(s) rebuilt with no version change' && ck ok ok "count line says how many were suppressed" || ck "$out" "count-line" "suppressed count line"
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
  # versions replace revs when both refs resolve one; one missing => revs
  printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" > "$TMP/up.ver"
  printf 'hello 1.2.3 1.2.4\n' > "$TMP/vers"
  out="$(NIXPM_TEST_VERSIONS="$TMP/vers" PATH="$TMP/shim:$NONIXPATH" _v2_upgrade_summary "$TMP/up.ver")"
  ck "$out" "hello: 1.2.3 -> 1.2.4" "version transition replaces revs when both versions resolve"
  printf 'hello 1.2.3 \n' > "$TMP/vers"
  out="$(NIXPM_TEST_VERSIONS="$TMP/vers" PATH="$TMP/shim:$NONIXPATH" _v2_upgrade_summary "$TMP/up.ver")"
  ck "$out" "hello: old -> new" "one unresolved side falls back to the rev/ref transition, not a half version"
  printf 'hello 1.2.3 1.2.3\n' > "$TMP/vers"
  out="$(NIXPM_TEST_VERSIONS="$TMP/vers" PATH="$TMP/shim:$NONIXPATH" _v2_upgrade_summary "$TMP/up.ver")"
  ck "$out" "" "same-version rows are dropped (a snapshot bump must not print 1.3.2 -> 1.3.2)"
  # issue #29 review r1 (F1/F4): the count is suppression, not display
  # arithmetic. Two identical upgrade lines are two rows before sort -u, so
  # they must not be reported as a same-version rebuild.
  printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" > "$TMP/up.dup"
  printf 'hello 1.0.0 2.0.0\n' > "$TMP/vers.dup"
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.dup" NIXPM_TEST_VERSIONS="$TMP/vers.dup" pv "$TMP/up.clean")"
  printf '%s' "$out" | grep -q 'hello: 1.0.0 -> 2.0.0' && ck ok ok "duplicate upgrade lines render a version row" || ck "$out" "dup-row" "duplicate row"
  ck "$(printf '%s' "$out" | grep -c 'hello: 1.0.0 -> 2.0.0')" 1 "duplicate upgrade lines render once (fails if sort -u is dropped)"
  printf '%s' "$out" | grep -q 'more package(s) rebuilt' && ck "$out" "dup-count" "duplicate lines are not same-version rebuilds" || ck ok ok "duplicate lines add no rebuild count"
  # F4: nothing suppressed means no count line at all.
  printf 'hello 1.0.0 2.0.0\n' > "$TMP/vers.one"
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.ver" NIXPM_TEST_VERSIONS="$TMP/vers.one" pv "$TMP/up.clean")"
  printf '%s' "$out" | grep -q 'more package(s) rebuilt' && ck "$out" "one-count" "no count line when nothing was suppressed" || ck ok ok "no count line when nothing was suppressed"
  # F1(c): a line that starts with `upgrading ` but has no full record must
  # warn, not become the reassuring snapshot-refresh line.
  printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old'" > "$TMP/up.bad"
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.bad" pv "$TMP/up.clean")"
  printf '%s' "$out" | grep -q 'could not be summarised' && ck ok ok "unparseable upgrade line is reported" || ck "$out" "bad-line" "unparseable line warning"
  printf '%s' "$out" | grep -q 'snapshot refreshed' && ck "$out" "bad-snapshot" "unparseable line is not sold as a snapshot refresh" || ck ok ok "unparseable line does not claim no version change"
  printf '%s' "$out" | grep -qi 'up to date' && ck "$out" "bad-uptodate" "unparseable line is not sold as up to date" || ck ok ok "unparseable line is not sold as up to date"
  # F3: a failing eval (rc 1, empty stdout) still falls back to the rev row.
  out="$(NIXPM_TEST_UPGRADE_OUT="$TMP/up.ver" NIXPM_TEST_VERSIONS="$TMP/vers.dup" NIXPM_TEST_VERSION_FAIL=1 pv "$TMP/up.clean")"
  printf '%s' "$out" | grep -q 'hello: old -> new' && ck ok ok "a failing version eval falls back to the rev row" || ck "$out" "eval-fail" "failing eval fallback"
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

  step "upgrade progress R4: preview stays summary-only (no live/ticker)"
  cat > "$TMP/up.livefam" <<'NIXERR'
unpacking 'https://example.org/nixpkgs.tar.gz' into the Git cache...
upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'
these 3 derivations will be built:
  /nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0
these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):
  /nix/store/k4bzskch1ps0vms9xvnr28rb31rv8kn9-builder.pl
building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'...
NIXERR
  NIXPM_BACKEND=v2 NIXPM_PROFILE_DIR="$TMP/upv2" NIXPM_TEST_PLIST="$TMP/up.clean" NIXPM_MIN_INDEX_MEM_MB=0 \
    NIXPM_TEST_UPGRADE_OUT="$TMP/up.livefam" NIXPM_TEST_UPGRADE_SLEEP=2 NIXPM_UPGRADE_TICK_SECS=1 \
    PATH="$TMP/shim:$NONIXPATH" _preview_updates_v2 >"$TMP/prevq.out" 2>"$TMP/prevq.err"; rc=$?
  ck "$rc" 0 "preview with live-family fixture: rc=0"
  grep -q 'hello: old -> new' "$TMP/prevq.out" \
    && ck ok ok "preview renders the summary (positive control)" || ck "$(cat "$TMP/prevq.out")" "summary" "preview summary"
  if grep -qE '^  (Upgrading|Building|Fetching|fetched|building) ' "$TMP/prevq.out" "$TMP/prevq.err" \
     || grep -q 'upgrading\.\.\.' "$TMP/prevq.out" "$TMP/prevq.err"; then
    ck "$(cat "$TMP/prevq.out" "$TMP/prevq.err")" "none" "preview streams zero live-family and ticker lines"
  else
    ck ok ok "preview streams zero live-family and ticker lines"
  fi

  step "issue #36: no-jq guards in the sourced helpers"
  # Every v2 verb calls _require_jq in the main shell; _profile_list_json
  # carries its own die as the second line of defence. Both must exit 1 with
  # spec R3's message, never a raw 'jq: command not found'.
  out="$(PATH="$TMP/shim:$NOJQPATH" _profile_list_json 2>&1)"; rc=$?
  ck "$rc" 1 "_profile_list_json dies without jq"
  printf '%s' "$out" | grep -q "the v2 (nix profile) backend requires 'jq'" \
    && ck ok ok "_profile_list_json: spec R3 message" || ck "$out" lstjson-r3 "list-json R3 text"
  printf '%s' "$out" | grep -q 'nix profile install nixpkgs#jq' \
    && ck ok ok "_profile_list_json: names the fix" || ck "$out" lstjson-fix "list-json fix text"
  printf '%s' "$out" | grep -q 'command not found' \
    && ck "$out" lstjson-raw "_profile_list_json leaked a raw jq error" || ck ok ok "_profile_list_json: no raw jq error"
  out="$(NIXPM_BACKEND=v2 NIXPM_PROFILE_DIR="$TMP/upv2" NIXPM_TEST_PLIST="$TMP/up.clean" NIXPM_MIN_INDEX_MEM_MB=0 PATH="$TMP/shim:$NOJQPATH" _preview_updates_v2 2>&1)"; rc=$?
  ck "$rc" 1 "the update preview exits 1 without jq"
  printf '%s' "$out" | grep -q 'command not found' \
    && ck "$out" prev-raw "update preview leaked a raw jq error" || ck ok ok "update preview: no raw jq error"
  printf '%s' "$out" | grep -q "the v2 (nix profile) backend requires 'jq'" \
    && ck ok ok "update preview: spec R3 message" || ck "$out" prev-r3 "preview R3 text"
  printf '%s' "$out" | grep -q 'nix profile install nixpkgs#jq' \
    && ck ok ok "update preview: names the fix" || ck "$out" prev-fix "preview fix text"

  step "issue #17: preview honours NIXPM_ALLOW_UNFREE (sourced helper)"
  NIXPREFIX='nix --extra-experimental-features nix-command --extra-experimental-features flakes'
  : > "$TMP/log"
  pv "$TMP/up.clean" >/dev/null
  grep -qx "$NIXPREFIX profile upgrade --all --dry-run" "$TMP/log" \
    && ck ok ok "preview knob off: exact full argv, no --impure" || ck "$(cat "$TMP/log")" off-line "preview knob-off argv"
  ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=<unset>' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
    "preview knob off: every nix call ran without NIXPKGS_ALLOW_UNFREE"
  : > "$TMP/log"
  NIXPM_ALLOW_UNFREE=true pv "$TMP/up.clean" >/dev/null
  grep -qx "$NIXPREFIX profile upgrade --all --dry-run --impure" "$TMP/log" \
    && ck ok ok "preview knob on: --impure is the last argv token" || ck "$(cat "$TMP/log")" on-line "preview knob-on argv"
  grep -A1 -xF "$NIXPREFIX profile upgrade --all --dry-run --impure" "$TMP/log" | grep -qx 'env NIXPKGS_ALLOW_UNFREE=1' \
    && ck ok ok "preview knob on: the dry run's own call saw NIXPKGS_ALLOW_UNFREE=1" || ck "$(cat "$TMP/log")" env1 "preview knob-on env"

  # N1 (PR #23 round 1): the check must run before the capture, so a bad value
  # is visible from the preview path and not eaten by _upgrade_run_v2.
  : > "$TMP/log"
  out="$(NIXPM_ALLOW_UNFREE=tru pv "$TMP/up.clean")"; rc=$?
  ck "$rc" 0 "preview bad value: rc=0"
  ck "$(printf '%s\n' "$out" | grep -c 'NIXPM_ALLOW_UNFREE=tru not recognised; treating as off')" 1 \
    "preview bad value: one visible warning through _preview_updates_v2 (red on the pre-hoist head)"

  step "issue #17: NIXPM_ALLOW_UNFREE grammar"
  ck "$NIXPM_ALLOW_UNFREE" false "materialised default is a recognised OFF value"
  uf(){ local val="$1"; shift; NIXPM_ALLOW_UNFREE="$val" PATH="$TMP/shim:$NONIXPATH" _nix_x_unfree "$@" 2>&1; }
  : > "$TMP/log"
  out="$( { uf tru eval --json one; uf tru eval --json two; } )"
  ck "$(printf '%s\n' "$out" | grep -c 'NIXPM_ALLOW_UNFREE=tru not recognised; treating as off')" 1 \
    "tru: exactly one warning across two calls"
  grep -qx "$NIXPREFIX eval --json one" "$TMP/log" \
    && grep -qx "$NIXPREFIX eval --json two" "$TMP/log" \
    && ck ok ok "tru: both calls stay off (exact full argv)" || ck "$(cat "$TMP/log")" off-lines "tru argv"
  ck "$(grep -c -- '--impure' "$TMP/log")" 0 "tru: never appends --impure"
  ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=1' "$TMP/log")" 0 "tru: never exports the allow var"
  : > "$TMP/log"
  out="$(uf YES eval --json yes-one)"
  ck "$(printf '%s\n' "$out" | grep -c 'not recognised')" 0 "YES: no warning"
  grep -qx "$NIXPREFIX eval --json yes-one --impure" "$TMP/log" \
    && ck ok ok "YES: --impure appended after the subcommand" || ck "$(cat "$TMP/log")" on-line "YES argv"
  ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=1' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
    "YES: every nix call saw NIXPKGS_ALLOW_UNFREE=1"
  for v in '' false no 0 off; do
    : > "$TMP/log"
    out="$(uf "$v" eval --json "off-$v")"
    ck "$(printf '%s\n' "$out" | grep -c 'not recognised')" 0 "value '${v:-<empty>}': recognised off, silent"
    grep -qx "$NIXPREFIX eval --json off-$v" "$TMP/log" \
      && ck ok ok "value '${v:-<empty>}': exact off argv" || ck "$(cat "$TMP/log")" off-line "off argv '${v:-<empty>}'"
  done

  step "issue #17: upgrade failure excerpt (R3) and unfree hint (R4)"
  cat > "$TMP/err.long" <<'NIXERR'
unpacking 'https://example.org/nixpkgs.tar.gz' into the Git cache...
warning: 'upgrade' is a deprecated alias for 'profile upgrade'
error: Refusing to evaluate package 'bws-2.1.0' in /nix/store/xxx-source/pkgs/by-name/bw/bws/package.nix:68 because it has an unfree license ('unfree')
bws note 01
bws note 02
bws note 03
bws note 04
bws note 05
bws note 06
bws note 07
bws note 08
bws note 09
bws note 10
bws note 11
bws note 12
bws note 13
bws note 14
bws note 15
bws note 16
bws note 17
bws note 18
bws note 19
NIXERR
  cat > "$TMP/err.short" <<'NIXERR'
error: getting status of '/nix/store/missing-bws': No such file or directory
short detail one
short detail two
NIXERR
  cat > "$TMP/err.other" <<'NIXERR'
warning: some chatter
error: flake 'nixpkgs' does not provide attribute 'packages.x86_64-linux.not-found'
other detail one
NIXERR
  r3(){ local td="$1" f="$2"; rm -rf "$td"; mkdir -p "$td"; : > "$TMP/r3.sum"
        TMPDIR="$td" NIXPM_TEST_UPGRADE_FAIL=1 NIXPM_TEST_UPGRADE_FAIL_OUT="$f" \
          PATH="$TMP/shim:$NONIXPATH" _upgrade_run_v2 "$TMP/r3.sum" _nix_x profile upgrade --all \
          >"$TMP/r3.out" 2>"$TMP/r3.err"
        echo "$?" > "$TMP/r3.rc"; }
  r3 "$TMP/td.long" "$TMP/err.long"
  ck "$(cat "$TMP/r3.rc")" 1 "long block: nix's rc still returned"
  grep -qxF "  error: Refusing to evaluate package 'bws-2.1.0' in /nix/store/xxx-source/pkgs/by-name/bw/bws/package.nix:68 because it has an unfree license ('unfree')" "$TMP/r3.err" \
    && ck ok ok "long block: reason line appears verbatim, two-space indented" || ck "$(cat "$TMP/r3.err")" reason "reason excerpt"
  grep -qxF '  bws note 11' "$TMP/r3.err" \
    && ck ok ok "long block: 12th non-blank line included (cap slices from the head)" || ck "$(cat "$TMP/r3.err")" cap "twelfth line"
  ck "$(grep -cF 'bws note 12' "$TMP/r3.err")" 0 "long block: 13th line omitted"
  grep -qxF '  ... 8 later lines omitted ...' "$TMP/r3.err" \
    && ck ok ok "long block: marker counts the 8 omitted lines" || ck "$(cat "$TMP/r3.err")" marker "omission marker"
  awk '/has an unfree license/{r=NR} /later lines omitted/{m=NR} END{exit !(r && m && r<m)}' "$TMP/r3.err" \
    && ck ok ok "long block: marker sits below the reason" || ck "$(cat "$TMP/r3.err")" order "marker order"
  grep -qxF 'To manage these with nixpm, set NIXPM_ALLOW_UNFREE=true (or 1) in ~/.config/nixpm/config — see README.' "$TMP/r3.err" \
    && ck ok ok "unfree marker: hint names the knob and the config path" || ck "$(cat "$TMP/r3.err")" hint "unfree hint"
  ck "$(find "$TMP/td.long" -mindepth 1 | wc -l | tr -d ' ')" 0 "long block: temp file removed after the excerpt"
  r3 "$TMP/td.short" "$TMP/err.short"
  ck "$(cat "$TMP/r3.rc")" 1 "short block: nix's rc still returned"
  grep -qxF "  error: getting status of '/nix/store/missing-bws': No such file or directory" "$TMP/r3.err" \
    && ck ok ok "short block: excerpt printed" || ck "$(cat "$TMP/r3.err")" excerpt "short excerpt"
  ck "$(grep -c 'later lines omitted' "$TMP/r3.err")" 0 "short block: no omission marker under the cap"
  ck "$(grep -c 'NIXPM_ALLOW_UNFREE=true' "$TMP/r3.err")" 0 "short block: no unfree hint for a different failure"
  ck "$(find "$TMP/td.short" -mindepth 1 | wc -l | tr -d ' ')" 0 "short block: temp file removed"
  r3 "$TMP/td.other" "$TMP/err.other"
  ck "$(cat "$TMP/r3.rc")" 1 "other failure: nix's rc still returned"
  grep -qxF "  error: flake 'nixpkgs' does not provide attribute 'packages.x86_64-linux.not-found'" "$TMP/r3.err" \
    && ck ok ok "other failure: excerpt printed" || ck "$(cat "$TMP/r3.err")" excerpt "other excerpt"
  ck "$(grep -c 'NIXPM_ALLOW_UNFREE=true' "$TMP/r3.err")" 0 "other failure: no unfree hint"
  ck "$(find "$TMP/td.other" -mindepth 1 | wc -l | tr -d ' ')" 0 "other failure: temp file removed"

  cat > "$TMP/err.twoblock" <<'NIXERR'
error: transient early failure that must not be shown
retrying once
error: Refusing to evaluate package 'bws-2.1.0' in /nix/store/xxx-source/pkgs/by-name/bw/bws/package.nix:68 because it has an unfree license ('unfree')
final detail one
NIXERR
  r3 "$TMP/td.twoblock" "$TMP/err.twoblock"
  ck "$(cat "$TMP/r3.rc")" 1 "two error blocks: nix's rc still returned"
  grep -qxF "  error: Refusing to evaluate package 'bws-2.1.0' in /nix/store/xxx-source/pkgs/by-name/bw/bws/package.nix:68 because it has an unfree license ('unfree')" "$TMP/r3.err" \
    && ck ok ok "final reason printed verbatim (the anchor row below is the killer)" || ck "$(cat "$TMP/r3.err")" last-anchor "last-block reason"
  ck "$(grep -c 'transient early failure' "$TMP/r3.err")" 0 "an earlier error: block is never shown (red on a first-anchor mutant)"

  cat > "$TMP/err.twelve" <<'NIXERR'
error: boundary reason
b 02
b 03
b 04
b 05
b 06
b 07
b 08
b 09
b 10
b 11
b 12
NIXERR
  r3 "$TMP/td.twelve" "$TMP/err.twelve"
  ck "$(grep -c 'later lines omitted' "$TMP/r3.err")" 0 "exactly 12 non-blank lines: no omission marker"
  grep -qxF '  b 12' "$TMP/r3.err" \
    && ck ok ok "exactly 12: the last line is shown" || ck "$(cat "$TMP/r3.err")" twelve "twelfth line shown"

  cat > "$TMP/err.blank" <<'NIXERR'
error: blank line in the block
b 02
b 03

b 05
b 06
b 07
b 08
b 09
b 10
b 11
b 12
b 13
b 14
NIXERR
  r3 "$TMP/td.blank" "$TMP/err.blank"
  ck "$(grep -Ec '^  (error: blank line in the block|b [0-9]+)$' "$TMP/r3.err")" 12 "blank line inside the block is skipped, not printed"
  grep -qxF '  ... 1 later lines omitted ...' "$TMP/r3.err" \
    && ck ok ok "blank line does not count toward the cap (13 non-blank -> one omitted)" || ck "$(cat "$TMP/r3.err")" blank-cap "blank cap"

  cat > "$TMP/err.noanchor" <<'NIXERR'
warning: only chatter here
fatal: a failure with no error: line
NIXERR
  r3 "$TMP/td.noanchor" "$TMP/err.noanchor"
  ck "$(cat "$TMP/r3.rc")" 1 "no anchor: nix's rc still returned"
  ck "$(wc -c < "$TMP/r3.err" | tr -d ' ')" 0 "no anchor: nothing is dumped (red if the anchor guard is dropped)"

  r3on(){ local td="$1" f="$2"; rm -rf "$td"; mkdir -p "$td"; : > "$TMP/r3.sum"
        NIXPM_ALLOW_UNFREE=true TMPDIR="$td" NIXPM_TEST_UPGRADE_FAIL=1 NIXPM_TEST_UPGRADE_FAIL_OUT="$f" \
          PATH="$TMP/shim:$NONIXPATH" _upgrade_run_v2 "$TMP/r3.sum" _nix_x profile upgrade --all \
          >"$TMP/r3o.out" 2>"$TMP/r3o.err"
        echo "$?" > "$TMP/r3.rc"; }
  r3on "$TMP/td.on" "$TMP/err.long"
  grep -qF 'has an unfree license' "$TMP/r3o.err" \
    && ck ok ok "knob on + unfree failure: the reason is still shown" || ck "$(cat "$TMP/r3o.err")" on-reason "knob-on reason"
  ck "$(grep -c 'NIXPM_ALLOW_UNFREE=true' "$TMP/r3o.err")" 0 "knob already on: the hint is suppressed (it would name a set knob)"
  r3ok(){ local td="$1"; rm -rf "$td"; mkdir -p "$td"; : > "$TMP/r3.sum"
          TMPDIR="$td" NIXPM_TEST_UPGRADE_OUT="$TMP/up.out" \
            PATH="$TMP/shim:$NONIXPATH" _upgrade_run_v2 "$TMP/r3.sum" _nix_x profile upgrade --all \
            >"$TMP/r3s.out" 2>"$TMP/r3s.err"
          echo "$?" > "$TMP/r3.rc"; }
  r3ok "$TMP/td.ok"
  ck "$(cat "$TMP/r3.rc")" 0 "success: rc=0"
  ck "$(wc -c < "$TMP/r3s.out" | tr -d ' ')" 0 "success: no stdout"
  ck "$(wc -c < "$TMP/r3s.err" | tr -d ' ')" 0 "success: zero new stderr lines"
  ck "$(grep -c 'upgrading' "$TMP/r3.sum")" 2 "success: summary capture unchanged"
  ck "$(find "$TMP/td.ok" -mindepth 1 | wc -l | tr -d ' ')" 0 "success: temp file removed"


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
printf '%s\n' "$r" | grep -q 'much RAM, in MiB' \
  && ck ok ok "help labels the gate in MiB" || ck "$r" help-mib "help MiB"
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

# Issue #36: the no-jq die is a per-verb contract, not a list-only quirk.
# These rows pin what a user sees on each verb — exit 1, the spec R3 message,
# no raw jq noise — rather than one particular guard line. _require_jq is the
# first line of defence; _profile_list_json's own die is the second.
nojq_die(){
  local label="$1"; shift
  local r rc
  r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$TMP/shim:$NOJQPATH" "$@" 2>&1)"; rc=$?
  ck "$rc" 1 "jq missing: $label exits 1"
  printf '%s' "$r" | grep -q "the v2 (nix profile) backend requires 'jq'" \
    && ck ok ok "$label: spec R3 message" || ck "$r" r3 "$label R3 message"
  printf '%s' "$r" | grep -q 'nix profile install nixpkgs#jq' \
    && ck ok ok "$label: names the fix" || ck "$r" jq-fix "$label fix text"
  printf '%s' "$r" | grep -q 'command not found' \
    && ck "$r" raw-jq "$label leaked a raw jq error" || ck ok ok "$label: no raw jq error"
}

: > "$TMP/log"
nojq_die "v2 list (M1: die not swallowed by the subshell)" list
nojq_die apps apps
nojq_die list-derivations list-derivations
nojq_die install install hello
nojq_die remove remove hello
nojq_die upgrade upgrade hello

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

# nix 2.36 makes `registry pin` a silent no-op when the ref is already a
# final lock: it rewrites the same tarball and exits 0, so an update on a
# pinned box would never move. The fix clears the user entry first; this
# fixture proves the remove happens between the list and the pin.
printf 'user   flake:nixpkgs https://releases.example/old.tar.zst\n' > "$TMP/reg"
mkdir -p "$H/.config/nix"; printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_REGISTRY="$TMP/reg" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "v2 update with an existing pin rc=0"
awk '/registry list/{l=NR} /registry remove nixpkgs/{rm=NR} /registry pin nixpkgs/{p=NR} END{exit !(l && rm && p && rm>l && p>rm)}' "$TMP/log" \
  && ck ok ok "existing pin cleared before the re-pin (2.36 silent-no-op guard)" \
  || ck "$(cat "$TMP/log")" "list<remove<pin" "pin refresh ordering"

: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "branch ref update with a locked base pin rc=0"
awk '/registry remove nixpkgs$/{rm=NR} /registry pin nixpkgs\/nixos-24\.05/{p=NR} END{exit !(rm && p && p>rm)}' "$TMP/log" \
  && ck ok ok "branch ref clears the locked base entry before pinning" \
  || ck "$(cat "$TMP/log")" "base-remove<pin" "branch preclear ordering"

mkdir -p "$H/.config/nix"; printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_REGISTRY="$TMP/reg" NIXPM_TEST_PIN_HARD_FAIL=1 NIXPM_TEST_PIN_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "failed refresh (offline) rc=1"
printf '%s' "$r" | grep -q 'the previous pin was restored' && ck ok ok "failure says the previous pin was restored" || ck "$r" "restored" "restore message"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "registry file restored after nix clobbered it (the assertion now bites)"

# Both entries present, exact clear succeeds, base clear fails: the registry
# must come back with BOTH entries, not with the first one already gone.
printf '{"flakes":[{"from":{"id":"nixpkgs","type":"indirect"},"to":{"rev":"old"}},{"from":{"id":"nixpkgs/nixos-24.05","type":"indirect"},"to":{"rev":"oldb"}}],"version":2}\n' > "$H/.config/nix/registry.json"
cp "$H/.config/nix/registry.json" "$TMP/reg-before"
printf 'user   flake:nixpkgs https://releases.nixos.org/base.tar.zst\nuser   flake:nixpkgs/nixos-24.05 https://releases.nixos.org/branch.tar.zst\n' > "$TMP/reg2"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg2" NIXPM_TEST_REMOVE_CLOBBER=1 NIXPM_TEST_REMOVE_FAIL_BASE=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "failed base clear rc=1"
printf '%s' "$r" | grep -q "Could not clear the existing 'nixpkgs' pin" && ck ok ok "failed base clear names the entry" || ck "$r" "msg" "base clear message"
ck "$(cat "$H/.config/nix/registry.json")" "$(cat "$TMP/reg-before")" "partial clear restored the whole file (both entries back)"

# An unreadable registry must be an error, not "nothing pinned here".
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_REGISTRY_LIST_FAIL=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "unreadable registry rc=1 (no blind pin)"
printf '%s' "$r" | grep -q 'refusing to pin blind' && ck ok ok "unreadable registry message names the refusal" || ck "$r" "blind" "blind-pin message"
grep -q 'registry pin' "$TMP/log" && ck "$(cat "$TMP/log")" "no-pin" "no pin after a failed registry read" || ck ok ok "no pin call after a failed registry read"

# The 2.31 retry path also has to restore when its second pin fails.
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_REGISTRY="$TMP/reg" NIXPM_TEST_PIN_FAIL_ALWAYS=1 NIXPM_TEST_PIN_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "retry-path failure rc=1"
printf '%s' "$r" | grep -q 'even after removing the stale entry' && ck ok ok "retry-path failure reports the dead end" || ck "$r" "msg" "retry failure message"
ck "$(cat "$H/.config/nix/registry.json")" "$(cat "$TMP/reg-before")" "retry-path failure restores the registry"
rm -f "$H/.config/nix/registry.json"

# Issue #28 R2: per-entry replacement warnings. Warn once for each cleared
# entry, naming that entry's own ref and URL; channel snapshots are silent.
printf 'user   flake:nixpkgs https://example.test/fork-base.tar.zst\nuser   flake:nixpkgs/nixos-24.05 https://example.test/fork-branch.tar.zst\n' > "$TMP/reg-fork"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-fork" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "R2: fork exact+base pins update rc=0"
ck "$(printf '%s\n' "$r" | grep -c '^=> replacing the existing')" 2 "R2: exact+base fork pins emit exactly 2 warnings"
printf '%s\n' "$r" | grep -qxF "=> replacing the existing 'nixpkgs/nixos-24.05' pin (https://example.test/fork-branch.tar.zst) with the channel snapshot." \
  && ck ok ok "R2: exact warn names the branch ref and its url" || ck "$r" "exact-warn" "R2 exact warn line"
printf '%s\n' "$r" | grep -qxF "=> replacing the existing 'nixpkgs' pin (https://example.test/fork-base.tar.zst) with the channel snapshot." \
  && ck ok ok "R2: base warn names nixpkgs and its url" || ck "$r" "base-warn" "R2 base warn line"

# Default ref with a fork pin: one warning, never an extra base pair.
printf 'user   flake:nixpkgs https://example.test/fork-base.tar.zst\n' > "$TMP/reg-fork-default"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_REGISTRY="$TMP/reg-fork-default" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "R2: default ref fork pin update rc=0"
ck "$(printf '%s\n' "$r" | grep -c '^=> replacing the existing')" 1 "R2: default ref + fork pin emits exactly 1 warning"
printf '%s\n' "$r" | grep -qxF "=> replacing the existing 'nixpkgs' pin (https://example.test/fork-base.tar.zst) with the channel snapshot." \
  && ck ok ok "R2: default-ref warn names nixpkgs and its url" || ck "$r" "default-warn" "R2 default warn line"

# Channel URLs are excluded in both slots; cross the two prefixes so each
# exclusion condition is exercised in the exact and the base position (MED-1).
printf 'user   flake:nixpkgs/nixos-24.05 https://releases.nixos.org/branch.tar.zst\nuser   flake:nixpkgs https://channels.nixos.org/base.tar.zst\n' > "$TMP/reg-chan1"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-chan1" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "R2: channel urls (exact=releases, base=channels) update rc=0"
ck "$(printf '%s\n' "$r" | grep -c '^=> replacing the existing')" 0 "R2: exact=releases base=channels emit 0 warnings"
printf 'user   flake:nixpkgs/nixos-24.05 https://channels.nixos.org/branch.tar.zst\nuser   flake:nixpkgs https://releases.nixos.org/base.tar.zst\n' > "$TMP/reg-chan2"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-chan2" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "R2: channel urls (exact=channels, base=releases) update rc=0"
ck "$(printf '%s\n' "$r" | grep -c '^=> replacing the existing')" 0 "R2: exact=channels base=releases emit 0 warnings"

# Branch ref with an exact entry only: the single cleared entry warns once.
printf 'user   flake:nixpkgs/nixos-24.05 https://example.test/exact-only.tar.zst\n' > "$TMP/reg-exact-only"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-exact-only" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "R2: exact-only branch pin update rc=0"
ck "$(printf '%s\n' "$r" | grep -c '^=> replacing the existing')" 1 "R2: exact-only branch pin emits exactly 1 warning"
printf '%s\n' "$r" | grep -qxF "=> replacing the existing 'nixpkgs/nixos-24.05' pin (https://example.test/exact-only.tar.zst) with the channel snapshot." \
  && ck ok ok "R2: exact-only warn names the branch ref and its url" || ck "$r" "exact-only-warn" "R2 exact-only warn line"

# No entries at all: nothing replaced, no warning.
: > "$TMP/reg-empty"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-empty" run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 0 "R2: empty registry update rc=0"
ck "$(printf '%s\n' "$r" | grep -c '^=> replacing the existing')" 0 "R2: no entries emit 0 warnings"

# Issue #28 R3: the restore message says whether a pin actually existed.
mkdir -p "$H/.config/nix"
printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-empty" NIXPM_TEST_PIN_HARD_FAIL=1 NIXPM_TEST_PIN_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "R3: no-entry hard-fail rc=1"
printf '%s\n' "$r" | grep -qxF "==> nix registry pin 'nixpkgs/nixos-24.05' failed; the registry file was restored (no pin was written)." \
  && ck ok ok "R3: no-entry failure says the registry file was restored (no pin written)" || ck "$r" "no-pin-msg" "R3 no-pin wording"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "R3: no-entry failure restored the registry file"

printf 'user   flake:nixpkgs/nixos-24.05 https://releases.nixos.org/branch.tar.zst\n' > "$TMP/reg-exact"
printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-exact" NIXPM_TEST_PIN_HARD_FAIL=1 NIXPM_TEST_PIN_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "R3: exact-entry hard-fail rc=1"
printf '%s\n' "$r" | grep -qxF "==> nix registry pin 'nixpkgs/nixos-24.05' failed; the previous pin was restored." \
  && ck ok ok "R3: exact-entry failure says the previous pin was restored" || ck "$r" "prev-msg" "R3 exact previous-pin wording"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "R3: exact-entry failure restored the registry file"

printf 'user   flake:nixpkgs https://releases.nixos.org/base.tar.zst\n' > "$TMP/reg-base-only"
printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-base-only" NIXPM_TEST_PIN_HARD_FAIL=1 NIXPM_TEST_PIN_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "R3: base-only-entry hard-fail rc=1"
printf '%s\n' "$r" | grep -qxF "==> nix registry pin 'nixpkgs/nixos-24.05' failed; the previous pin was restored." \
  && ck ok ok "R3: base-only entry failure says the previous pin was restored" || ck "$r" "base-prev-msg" "R3 base-only previous-pin wording"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "R3: base-only failure restored the registry file"

# Issue #28 R4 T1: failed exact clear restores the original file and never pins.
printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-exact" NIXPM_TEST_REMOVE_FAIL_EXACT=1 NIXPM_TEST_REMOVE_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "T1: branch ref + exact remove failure rc=1"
printf '%s\n' "$r" | grep -q "Could not clear the existing 'nixpkgs/nixos-24.05' pin" \
  && ck ok ok "T1: failed exact clear names the entry" || ck "$r" "clear-msg" "T1 clear failure message"
grep -q 'registry pin' "$TMP/log" && ck "$(cat "$TMP/log")" "no-pin" "T1 pin called after failed clear" || ck ok ok "T1: no pin call after failed exact clear"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "T1: registry file restored to the original (clobber gone)"

# Issue #28 R4 T2: a registry with no entry for the ref is still backed up and
# restored when the pin clobbers it and fails (unconditional backup).
printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_REGISTRY="$TMP/reg-empty" NIXPM_TEST_PIN_HARD_FAIL=1 NIXPM_TEST_PIN_CLOBBER=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "T2: no-entry clobbering pin failure rc=1"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "T2: registry file without an entry comes back after clobber"

# Issue #28 R4 T3: exact registry read succeeds, base read fails (2nd call).
printf 'ORIGINAL\n' > "$H/.config/nix/registry.json"
rm -f "$TMP/reglist.count"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixpkgs/nixos-24.05 NIXPM_TEST_REGISTRY="$TMP/reg-base-only" NIXPM_TEST_REGISTRY_LIST_FAIL_ON=2 NIXPM_TEST_PIN_CLOBBER_ANY=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "T3: base registry read failure rc=1"
printf '%s\n' "$r" | grep -qF "Could not read the flake registry ('nix registry list' failed); refusing to pin blind." \
  && ck ok ok "T3: base read failure names the refusal" || ck "$r" "read-msg" "T3 read failure message"
ck "$(grep -c 'registry list' "$TMP/log")" 2 "T3: exact read succeeded and base read was the 2nd registry list call"
grep -q 'registry pin' "$TMP/log" && ck "$(cat "$TMP/log")" "no-pin" "T3 pin called after failed base read" || ck ok ok "T3: no pin call after failed base read"
ck "$(cat "$H/.config/nix/registry.json")" "ORIGINAL" "T3: registry file unchanged after failed read"

ln -sf "$TMP/v2store/xyz-profile" "$VP/channels-1-link"
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" generations 2>&1)"; rc=$?
ck "$rc" 0 "v2 generations rc=0"
printf '%s' "$r" | grep -q 'legacy nix-channel snapshots' && ck ok ok "v2 generations labels the channels profile as legacy" || ck "$r" "legacy" "channels label"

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

# issue #29 review r1 (F2): the applied surface gets the same filtering.
printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" > "$TMP/up.app.one"
printf 'hello 1.0.0 2.0.0\n' > "$TMP/vers.app.one"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/up.app.one" NIXPM_TEST_VERSIONS="$TMP/vers.app.one" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "applied all-changed rc=0"
printf '%s' "$r" | grep -q 'hello: 1.0.0 -> 2.0.0' && ck ok ok "applied summary renders the version row" || ck "$r" "app-row" "applied version row"
printf '%s' "$r" | grep -q 'package(s) rebuilt with no version change' && ck "$r" "app-zero" "all-changed applied summary has no count line" || ck ok ok "all-changed applied summary has no count line"

printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" > "$TMP/up.app.dup"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/up.app.dup" NIXPM_TEST_VERSIONS="$TMP/vers.app.one" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "applied duplicate rc=0"
ck "$(printf '%s' "$r" | grep -c 'hello: 1.0.0 -> 2.0.0')" 1 "applied duplicate lines render once (fails if sort -u is dropped)"
printf '%s' "$r" | grep -q 'package(s) rebuilt with no version change' && ck "$r" "app-dup-count" "applied duplicate lines add no rebuild count" || ck ok ok "applied duplicate lines add no rebuild count"

printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old'" > "$TMP/up.app.bad"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/up.app.bad" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "applied unparseable rc=0"
printf '%s' "$r" | grep -q 'could not be summarised' && ck ok ok "applied unparseable line is reported" || ck "$r" "app-bad-warn" "applied unparseable warning"
printf '%s' "$r" | grep -qi 'up to date' && ck "$r" "app-bad-uptodate" "applied unparseable line is not sold as up to date" || ck ok ok "applied unparseable line is not sold as up to date"
printf '%s' "$r" | grep -q 'Upgrades applied' && ck "$r" "app-bad-applied" "applied unparseable line is not sold as an applied block" || ck ok ok "applied unparseable line is not sold as an applied block"

printf "%s\n" "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" "upgrading 'legacyPackages.x86_64-linux.ghi' from flake 'https://example/old' to 'https://example/new'" > "$TMP/up.app.mix"
printf 'hello 1.0.0 2.0.0\nghi 3.0.0 3.0.0\n' > "$TMP/vers.app.mix"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/up.app.mix" NIXPM_TEST_VERSIONS="$TMP/vers.app.mix" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "applied mixed rc=0"
printf '%s' "$r" | grep -q 'hello: 1.0.0 -> 2.0.0' && ck ok ok "applied mixed renders the changed row" || ck "$r" "app-mix-row" "applied mixed row"
printf '%s' "$r" | grep -qE '(^|[^0-9])1 package\(s\) rebuilt' && ck ok ok "applied mixed counts the suppressed row" || ck "$r" "app-mix-count" "applied mixed count"
printf 'hello 1.0.0 1.0.0\nghi 3.0.0 3.0.0\n' > "$TMP/vers.app.same"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/up.app.mix" NIXPM_TEST_VERSIONS="$TMP/vers.app.same" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "applied all-same rc=0"
printf '%s' "$r" | grep -q 'Upgrades applied: 2 package(s) rebuilt with no version change' && ck ok ok "applied all-same collapses to one line with the right count" || ck "$r" "app-same" "applied all-same line"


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

step "issue #53: v2 install/remove success lines and failure knobs"
I53O="$TMP/i53.out"; I53E="$TMP/i53.err"

# R1: single v2 install — exact success line on stdout only.
: > "$TMP/log"
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello >"$I53O" 2>"$I53E"; rc=$?
ck "$rc" 0 "issue #53: single install rc=0"
ck "$(grep -cxF '==> Installed hello.' "$I53O")" 1 "issue #53: single install prints exact Installed line once on stdout"
ck "$(grep -cxF '==> Installed hello.' "$I53E")" 0 "issue #53: single install success line absent from stderr"
awk '$0 == "==> Installing hello..." {i1=NR} $0 == "==> Installed hello." {d1=NR} END {exit !(i1 && d1 && i1<d1)}' "$I53O" \
  && ck ok ok "issue #53: Installing hello... precedes Installed hello." \
  || ck "$(cat "$I53O")" "install-order" "issue #53 single install order"
grep -q 'profile install nixpkgs#hello' "$TMP/log" && ck ok ok "issue #53: single install logged profile install" || ck "$(cat "$TMP/log")" "profile-install" "issue #53 install call logged"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "issue #53 single install makes ZERO nix-env/nix-channel calls" || ck ok ok "issue #53 single install never calls nix-env or nix-channel"
ck "$(grep -c 'simulated profile .* failure' "$I53E")" 0 "issue #53: unset failure knobs stay inert"

# R1: multi-package install — one confirmation per package, in order.
: > "$TMP/log"
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello neovim >"$I53O" 2>"$I53E"; rc=$?
ck "$rc" 0 "issue #53: multi install rc=0"
awk '$0 == "==> Installing hello..." {i1=NR} $0 == "==> Installed hello." {d1=NR} $0 == "==> Installing neovim..." {i2=NR} $0 == "==> Installed neovim." {d2=NR} END {exit !(i1 && d1 && i2 && d2 && i1<d1 && d1<i2 && i2<d2)}' "$I53O" \
  && ck ok ok "issue #53: multi install confirms each package in order" \
  || ck "$(cat "$I53O")" "multi-order" "issue #53 multi install order"
ck "$(grep -c '^==> Installed ' "$I53O")" 2 "issue #53: multi install prints exactly two Installed lines"

# R1: install failure — die as before, no success line.
: > "$TMP/log"
r="$(NIXPM_TEST_INSTALL_FAIL=1 NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello 2>&1)"; rc=$?
ck "$rc" 1 "issue #53: install failure rc=1"
printf '%s\n' "$r" | grep -qF "Install failed for 'hello'." && ck ok ok "issue #53: install failure keeps existing die message" || ck "$r" "install-failed-msg" "issue #53 install die message"
ck "$(printf '%s\n' "$r" | grep -cxF '==> Installed hello.')" 0 "issue #53: install failure prints zero success lines"
grep -q 'profile install nixpkgs#hello' "$TMP/log" && ck ok ok "issue #53: failed install still logged the profile install call" || ck "$(cat "$TMP/log")" "profile-install" "issue #53 failed install log"

# R1: nix stderr warning lands before the success line (separate captures
# prove the stream, combined capture proves the order).
: > "$TMP/log"
NIXPM_TEST_PROFILE_STDERR='warning: simulated nix warning' NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello >"$I53O" 2>"$I53E"; rc=$?
ck "$rc" 0 "issue #53: stderr fixture install rc=0"
grep -qxF 'warning: simulated nix warning' "$I53E" && ck ok ok "issue #53: simulated nix warning lands on stderr" || ck "$(cat "$I53E")" "warning-line" "issue #53 stderr warning"
grep -qxF '==> Installed hello.' "$I53O" && ck ok ok "issue #53: stderr fixture install still prints success on stdout" || ck "$(cat "$I53O")" "installed-line" "issue #53 stderr fixture success"
r="$(NIXPM_TEST_PROFILE_STDERR='warning: simulated nix warning' NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello 2>&1)"; rc=$?
ck "$rc" 0 "issue #53: combined-capture stderr fixture rc=0"
printf '%s\n' "$r" | awk '$0 == "warning: simulated nix warning" {w=NR} $0 == "==> Installed hello." {d=NR} END {exit !(w && d && w<d)}' \
  && ck ok ok "issue #53: combined capture puts the nix warning before Installed hello." \
  || ck "$r" "warning-order" "issue #53 combined stderr order"

# R2: single v2 remove — exact success line on stdout only.
: > "$TMP/log"
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" remove hello >"$I53O" 2>"$I53E"; rc=$?
ck "$rc" 0 "issue #53: single remove rc=0"
ck "$(grep -cxF '==> Removed hello.' "$I53O")" 1 "issue #53: single remove prints exact Removed line once on stdout"
ck "$(grep -cxF '==> Removed hello.' "$I53E")" 0 "issue #53: single remove success line absent from stderr"
awk '$0 == "==> Removing hello..." {i1=NR} $0 == "==> Removed hello." {d1=NR} END {exit !(i1 && d1 && i1<d1)}' "$I53O" \
  && ck ok ok "issue #53: Removing hello... precedes Removed hello." \
  || ck "$(cat "$I53O")" "remove-order" "issue #53 single remove order"
grep -q 'profile remove 9223372036854775807' "$TMP/log" && ck ok ok "issue #53: single remove logged profile remove key" || ck "$(cat "$TMP/log")" "profile-remove" "issue #53 remove call logged"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "issue #53 single remove makes ZERO nix-env/nix-channel calls" || ck ok ok "issue #53 single remove never calls nix-env or nix-channel"

# R2: multi-package remove — one confirmation per package, in order.
: > "$TMP/log"
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" remove hello neovim >"$I53O" 2>"$I53E"; rc=$?
ck "$rc" 0 "issue #53: multi remove rc=0"
awk '$0 == "==> Removing hello..." {i1=NR} $0 == "==> Removed hello." {d1=NR} $0 == "==> Removing neovim..." {i2=NR} $0 == "==> Removed neovim." {d2=NR} END {exit !(i1 && d1 && i2 && d2 && i1<d1 && d1<i2 && i2<d2)}' "$I53O" \
  && ck ok ok "issue #53: multi remove confirms each package in order" \
  || ck "$(cat "$I53O")" "multi-remove-order" "issue #53 multi remove order"
ck "$(grep -c '^==> Removed ' "$I53O")" 2 "issue #53: multi remove prints exactly two Removed lines"

# R2: remove failure — die as before, no success line.
: > "$TMP/log"
r="$(NIXPM_TEST_REMOVE_FAIL=1 NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" remove hello 2>&1)"; rc=$?
ck "$rc" 1 "issue #53: remove failure rc=1"
printf '%s\n' "$r" | grep -qF "Remove failed for 'hello'." && ck ok ok "issue #53: remove failure keeps existing die message" || ck "$r" "remove-failed-msg" "issue #53 remove die message"
ck "$(printf '%s\n' "$r" | grep -cxF '==> Removed hello.')" 0 "issue #53: remove failure prints zero success lines"
grep -q 'profile remove 9223372036854775807' "$TMP/log" && ck ok ok "issue #53: failed remove logged the profile remove call" || ck "$(cat "$TMP/log")" "profile-remove" "issue #53 failed remove log"

# R2: path element, matched by name: pkg (not the store key) is echoed and
# the GC hint still follows the success line.
cat > "$TMP/plist.path" <<'EOF'
{"version":1,"elements":{"/nix/store/aaaahellostorehash00000-hello-2.12.1":{"active":true,"priority":5,"name":"hello","storePaths":["/nix/store/aaaahellostorehash00000-hello-2.12.1"],"originalUrl":""}}}
EOF
: > "$TMP/log"
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist.path" run "$V2P" remove hello >"$I53O" 2>"$I53E"; rc=$?
ck "$rc" 0 "issue #53: path-element remove rc=0"
ck "$(grep -cxF '==> Removed hello.' "$I53O")" 1 "issue #53: path-element remove names the package, not the key"
rl="$(grep -nxF '==> Removed hello.' "$I53O" | cut -d: -f1)"
gl="$(grep -nxF "  Run 'nix-store --gc' to reclaim disk space." "$I53O" | cut -d: -f1)"
[[ -n "$rl" && -n "$gl" && "$rl" -lt "$gl" ]] && ck ok ok "issue #53: Removed hello. precedes the GC hint" || ck "$rl/$gl" "removed<gc" "issue #53 path-element order"
grep -qF 'profile remove /nix/store/aaaahellostorehash00000-hello-2.12.1' "$TMP/log" && ck ok ok "issue #53: path-element remove logged the exact path key" || ck "$(cat "$TMP/log")" "profile-remove-path" "issue #53 path key logged"

# R2: no-match and ambiguous-match removes keep the existing dies and print
# no success line.
cat > "$TMP/plist.nomatch" <<'EOF'
{"version":1,"elements":{"3221225472":{"active":true,"name":null,"attrPath":"neovim","storePaths":["/nix/store/bbbaenevimstorehash0000-neovim-0.10.0-bin"],"originalUrl":"github:NixOS/nixpkgs","inactive":false}}}
EOF
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist.nomatch" run "$V2P" remove hello 2>&1)"; rc=$?
ck "$rc" 1 "issue #53: no-match remove rc=1"
printf '%s\n' "$r" | grep -qF "No installed element matches 'hello'." && ck ok ok "issue #53: no-match remove keeps existing die message" || ck "$r" "nomatch-msg" "issue #53 no-match message"
ck "$(printf '%s\n' "$r" | grep -cxF '==> Removed hello.')" 0 "issue #53: no-match remove prints zero success lines"

cat > "$TMP/plist.ambig" <<'EOF'
{"version":1,"elements":{"111":{"active":true,"name":"hello","storePaths":["/nix/store/aaaahellostorehash00000-hello-2.12.1"],"originalUrl":""},"222":{"active":true,"name":"hello","storePaths":["/nix/store/ddddhellostorehash00000-hello-2.12.1"],"originalUrl":""}}}
EOF
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist.ambig" run "$V2P" remove hello 2>&1)"; rc=$?
ck "$rc" 1 "issue #53: ambiguous remove rc=1"
printf '%s\n' "$r" | grep -qF "'hello' matches several installed elements:" && ck ok ok "issue #53: ambiguous remove lists candidates" || ck "$r" "ambig-list" "issue #53 ambiguous list message"
printf '%s\n' "$r" | grep -qF 'Remove by the exact element key' && ck ok ok "issue #53: ambiguous remove names the exact-key remedy" || ck "$r" "ambig-hint" "issue #53 ambiguous remedy"
ck "$(printf '%s\n' "$r" | grep -cxF '==> Removed hello.')" 0 "issue #53: ambiguous remove prints zero success lines"

step "issue #17: NIXPM_ALLOW_UNFREE per call site (install, upgrade --all, targeted)"
NIXPREFIX='nix --extra-experimental-features nix-command --extra-experimental-features flakes'
# The install default-off case is also the unset/default path: the suite
# unsets NIXPM_ALLOW_UNFREE at the top and the script materialises false.
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello 2>&1)"; rc=$?
ck "$rc" 0 "install default-off rc=0"
grep -qx "$NIXPREFIX profile install nixpkgs#hello" "$TMP/log" \
  && ck ok ok "install knob off: exact full argv (no --impure)" || ck "$(cat "$TMP/log")" off-line "install knob-off argv"
ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=<unset>' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
  "install knob off: every nix call ran without NIXPKGS_ALLOW_UNFREE"
: > "$TMP/log"
r="$(NIXPM_ALLOW_UNFREE=true NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello 2>&1)"; rc=$?
ck "$rc" 0 "install knob on rc=0"
grep -qx "$NIXPREFIX profile install nixpkgs#hello --impure" "$TMP/log" \
  && ck ok ok "install knob on: --impure is the last argv token" || ck "$(cat "$TMP/log")" on-line "install knob-on argv"
grep -A1 -xF "$NIXPREFIX profile install nixpkgs#hello --impure" "$TMP/log" | grep -qx 'env NIXPKGS_ALLOW_UNFREE=1' \
  && ck ok ok "install knob on: the install call saw NIXPKGS_ALLOW_UNFREE=1" || ck "$(cat "$TMP/log")" env1 "install knob-on env"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "upgrade-all default-off rc=0"
grep -qx "$NIXPREFIX profile upgrade --all" "$TMP/log" \
  && ck ok ok "upgrade-all knob off: exact full argv (no --impure)" || ck "$(cat "$TMP/log")" off-line "upgrade-all knob-off argv"
ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=<unset>' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
  "upgrade-all knob off: every nix call ran without NIXPKGS_ALLOW_UNFREE"
: > "$TMP/log"
r="$(NIXPM_ALLOW_UNFREE=1 NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "upgrade-all knob on rc=0"
grep -qx "$NIXPREFIX profile upgrade --all --impure" "$TMP/log" \
  && ck ok ok "upgrade-all knob on: --impure is the last argv token" || ck "$(cat "$TMP/log")" on-line "upgrade-all knob-on argv"
grep -A1 -xF "$NIXPREFIX profile upgrade --all --impure" "$TMP/log" | grep -qx 'env NIXPKGS_ALLOW_UNFREE=1' \
  && ck ok ok "upgrade-all knob on: the upgrade call saw NIXPKGS_ALLOW_UNFREE=1" || ck "$(cat "$TMP/log")" env1 "upgrade-all knob-on env"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "targeted upgrade default-off rc=0"
grep -qx "$NIXPREFIX profile upgrade 9223372036854775807" "$TMP/log" \
  && ck ok ok "targeted knob off: exact full argv (no --impure)" || ck "$(cat "$TMP/log")" off-line "targeted knob-off argv"
ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=<unset>' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
  "targeted knob off: every nix call ran without NIXPKGS_ALLOW_UNFREE"
: > "$TMP/log"
r="$(NIXPM_ALLOW_UNFREE=yes NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" upgrade hello 2>&1)"; rc=$?
ck "$rc" 0 "targeted knob on rc=0"
grep -qx "$NIXPREFIX profile upgrade 9223372036854775807 --impure" "$TMP/log" \
  && ck ok ok "targeted knob on: --impure is the last argv token" || ck "$(cat "$TMP/log")" on-line "targeted knob-on argv"
grep -A1 -xF "$NIXPREFIX profile upgrade 9223372036854775807 --impure" "$TMP/log" | grep -qx 'env NIXPKGS_ALLOW_UNFREE=1' \
  && ck ok ok "targeted knob on: the upgrade call saw NIXPKGS_ALLOW_UNFREE=1" || ck "$(cat "$TMP/log")" env1 "targeted knob-on env"

: > "$TMP/log"
r="$(NIXPM_ALLOW_UNFREE=tru NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 run "$V2P" upgrade 2>&1)"; rc=$?
ck "$rc" 0 "upgrade-all tru: rc=0"
ck "$(printf '%s\n' "$r" | grep -c 'NIXPM_ALLOW_UNFREE=tru not recognised; treating as off')" 1 \
  "upgrade-all tru: one visible warning (N1: was swallowed by the captured stderr)"
ck "$(grep -c -- '--impure' "$TMP/log")" 0 "upgrade-all tru: no --impure in any nix call"

# ===== upgrade progress (card rev 3) =====
# Real-shape fixtures: 32-char base32 store hashes (24-char prefix + 8 digits),
# unique copying paths, real warning wordings, distinct building hashes.
up_copies(){ # $1 count, $2 start index (default 1)
  local n="$1" i="${2:-1}" end
  end=$((i + n - 1))
  while (( i <= end )); do
    printf "copying path '/nix/store/k4bzskch1ps0vms9xvnr28rb%08d-pkg%04d' from 'https://cache.nixos.org'...\n" "$i" "$i"
    i=$((i + 1))
  done
}
up_all(){ # $1 fixture; stdout/stderr -> $TMP/up.all.out / $TMP/up.all.err
  NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 \
    NIXPM_TEST_UPGRADE_OUT="$1" run "$V2P" upgrade >"$TMP/up.all.out" 2>"$TMP/up.all.err"
}

step "upgrade progress R1: live filtered mapping"
printf '%s\n' "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" > "$TMP/upg.hello"
printf 'hello 1.0.0 2.0.0\n' > "$TMP/upg.vers.hello"
NIXPM_TEST_VERSIONS="$TMP/upg.vers.hello" up_all "$TMP/upg.hello"; rc=$?
ck "$rc" 0 "live hello: rc=0"
ckf "$TMP/up.all.err" <(printf '  Upgrading hello...\n') "live hello: stderr is exactly the mapped Upgrading line"
grep -q '==> Upgrades applied:' "$TMP/up.all.out" && grep -q '  hello: 1.0.0 -> 2.0.0' "$TMP/up.all.out" \
  && ck ok ok "live hello: stdout summary row unchanged" || ck "$(cat "$TMP/up.all.out")" "summary" "live hello summary"
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 \
  NIXPM_TEST_UPGRADE_OUT="$TMP/upg.hello" NIXPM_TEST_VERSIONS="$TMP/upg.vers.hello" \
  run "$V2P" upgrade >"$TMP/upg.comb" 2>&1
awk '/  Upgrading hello\.\.\./{u=NR} /==> Upgrades applied:/{a=NR} END{exit !(u && a && u<a)}' "$TMP/upg.comb" \
  && ck ok ok "live hello: Upgrading line precedes the stdout summary (combined capture)" \
  || ck "$(cat "$TMP/upg.comb")" "order" "live hello order"

printf '%s\n' "upgrading 'legacyPackages.x86_64-linux.kdePackages.filelight' from flake 'https://example/old' to 'https://example/new'" > "$TMP/upg.dot"
up_all "$TMP/upg.dot"; rc=$?
ck "$rc" 0 "multi-dot attrPath: rc=0"
ckf "$TMP/up.all.err" <(printf '  Upgrading filelight...\n') "multi-dot attrPath displays the last segment (filelight)"

printf '%s\n' "upgrading 'legacyPackages.x86_64-linux.hello' from 'https://example/old' to 'https://example/new'" > "$TMP/upg.nonflake"
up_all "$TMP/upg.nonflake"; rc=$?
ck "$rc" 0 "non-flake upgrading: rc=0"
ck "$(wc -c < "$TMP/up.all.err" | tr -d ' ')" 0 "non-flake upgrading: no live Upgrading line (stderr empty)"
grep -q 'hello: old -> new' "$TMP/up.all.out" \
  && ck ok ok "non-flake upgrading: existing summary still renders it" || ck "$(cat "$TMP/up.all.out")" "summary" "non-flake summary"

{
  echo " upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'"
  echo "_these 2 derivations will be built:"
  echo " these 1 paths will be fetched (0 bytes download, 0 bytes unpacked):"
  echo "these  paths will be fetched (0 bytes download, 0 bytes unpacked):"
  echo "these 4 paths will be fetched (0 bytes download, 0 bytes unpacked): extra"
  echo "these 9 derivations will be built: extra"
  echo " building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'..."
  echo "building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'... extra"
  echo "these 100 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 99 1
  echo " copying path '/nix/store/k4bzskch1ps0vms9xvnr28rb99999999-decoy' from 'https://cache.nixos.org'..."
} > "$TMP/upg.decoys"
up_all "$TMP/upg.decoys"; rc=$?
ck "$rc" 0 "leading-whitespace/prefix decoys: rc=0"
ckf "$TMP/up.all.err" <(printf '  Fetching 100 path(s) (1.0 MiB download, 2.0 MiB unpacked)...\n') \
  "leading-whitespace/prefix decoys are all suppressed live (including copying-at-boundary decoy)"

{
  echo "these 3 derivations will be built:"
  echo "  /nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0"
  echo "  /nix/store/k4bzskch1ps0vms9xvnr28rb31rv8kn9-builder.pl"
  echo "  /nix/store/ffrfd4zdglbz0zwrrsp73qx7yxghznad-python3-3.14.10-env"
  echo "these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  echo "  /nix/store/k4bzskch1ps0vms9xvnr28rb00000001-listed-fetch-a"
  echo "  /nix/store/k4bzskch1ps0vms9xvnr28rb00000002-listed-fetch-b"
  echo "building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'..."
  echo "building '/nix/store/k4bzskch1ps0vms9xvnr28rb31rv8kn9-builder.pl.drv'..."
  echo "building '/nix/store/ffrfd4zdglbz0zwrrsp73qx7yxghznad-python3-3.14.10-env.drv'..."
  up_copies 99 1
  echo "  /nix/store/k4bzskch1ps0vms9xvnr28rb00000003-listed-interleave"
  up_copies 151 100
} > "$TMP/upg.phase"
cat > "$TMP/upg.phase.expected" <<'EOF'
  Building 3 derivation(s)...
  Fetching 250 path(s) (1.0 MiB download, 2.0 MiB unpacked)...
  building foo-1.0
  building builder.pl
  building python3-3.14.10-env
  fetched 100/250 paths...
  fetched 200/250 paths...
  fetched 250/250 paths...
EOF
up_all "$TMP/upg.phase"; rc=$?
ck "$rc" 0 "phase/building fixture: rc=0"
ckf "$TMP/up.all.err" "$TMP/upg.phase.expected" "phase/building fixture maps exactly 8 live lines"
grep -q 'copying path' "$TMP/up.all.err" && ck leak miss "raw copying line leaked live" || ck ok ok "no raw copying line appears live"
grep -q '/nix/store/' "$TMP/up.all.err" && ck leak miss "listed store path leaked live" || ck ok ok "no listed path line appears live"
grep -q 'listed' "$TMP/up.all.err" && ck leak miss "listed marker leaked live" || ck ok ok "interleaved listed line was suppressed"

{
  echo "these 100 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  echo "  /nix/store/k4bzskch1ps0vms9xvnr28rb00000004-listed-only"
  up_copies 99 1
} > "$TMP/upg.boundary"
up_all "$TMP/upg.boundary"; rc=$?
ck "$rc" 0 "listed-path boundary fixture: rc=0"
ckf "$TMP/up.all.err" <(printf '  Fetching 100 path(s) (1.0 MiB download, 2.0 MiB unpacked)...\n') \
  "listed-path boundary: the listed store line is not counted as a copying line (no fetched 100/100)"
grep -q 'fetched 100/100' "$TMP/up.all.err" && ck leak miss "listed-miscount emitted fetched 100/100" || ck ok ok "no fetched 100/100 from 99 copies + 1 listed line"

printf '%s\n' "these 2 paths will be fetched (1.0 GiB download (compressed), 2.0 GiB unpacked):" > "$TMP/upg.detail"
up_all "$TMP/upg.detail"; rc=$?
ck "$rc" 0 "fetch detail with inner paren: rc=0"
ckf "$TMP/up.all.err" <(printf '  Fetching 2 path(s) (1.0 GiB download (compressed), 2.0 GiB unpacked)...\n') \
  "fetch detail containing ')' is kept verbatim through the final '):'"

printf '%s\n' "these 1 derivations will be built:" > "$TMP/upg.one"
up_all "$TMP/upg.one"; rc=$?
ck "$rc" 0 "N=1 derivations header: rc=0"
ckf "$TMP/up.all.err" <(printf '  Building 1 derivation(s)...\n') "N=1 derivations prints literal '(s)'"

step "upgrade progress R1: milestone edge sequences"
{
  echo "these 37 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 37 1
} > "$TMP/upg.m37"
up_all "$TMP/upg.m37"; rc=$?
ck "$rc" 0 "milestone N=37: rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 37 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 37/37 paths...') "milestone N=37 prints only the final 37/37 line"

{
  echo "these 100 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 100 1
} > "$TMP/upg.m100"
up_all "$TMP/upg.m100"; rc=$?
ck "$rc" 0 "milestone N=100: rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 100 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 100/100 paths...') "milestone N=100 prints fetched 100/100 exactly once"

{
  echo "these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 305 1
} > "$TMP/upg.m250"
up_all "$TMP/upg.m250"; rc=$?
ck "$rc" 0 "milestone N=250 + 305 copies: rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 250 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 100/250 paths...' \
  '  fetched 200/250 paths...' \
  '  fetched 250/250 paths...') "milestone N=250 overrun guard: 305 copies emit no fetched 300/250"
grep -q '300/250' "$TMP/up.all.err" && ck leak miss "overrun printed fetched 300/250" || ck ok ok "no overrun milestone above N"

{
  echo "these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 150 1
  echo "these 500 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 350 151
} > "$TMP/upg.multi"
cat > "$TMP/upg.multi.expected" <<'EOF'
  Fetching 250 path(s) (1.0 MiB download, 2.0 MiB unpacked)...
  fetched 100/250 paths...
  Fetching 500 path(s) (1.0 MiB download, 2.0 MiB unpacked)...
  fetched 200/500 paths...
  fetched 300/500 paths...
  fetched 400/500 paths...
  fetched 500/500 paths...
EOF
up_all "$TMP/upg.multi"; rc=$?
ck "$rc" 0 "multi-header N=250 then N=500: rc=0"
ckf "$TMP/up.all.err" "$TMP/upg.multi.expected" "multi-header cumulative sequence (150 copies, header 500, 350 copies)"

{
  echo "these 250 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 260 1
  echo "these 100 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 10 261
} > "$TMP/upg.falling"
up_all "$TMP/upg.falling"; rc=$?
ck "$rc" 0 "falling header (N <= copied): rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 250 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 100/250 paths...' \
  '  fetched 200/250 paths...' \
  '  fetched 250/250 paths...' \
  '  Fetching 100 path(s) (1.0 MiB download, 2.0 MiB unpacked)...') \
  "falling header N<=copied prints header only and never reprints a reached total"

{
  up_copies 5 1
  echo "these 37 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 32 6
} > "$TMP/upg.prehdr"
up_all "$TMP/upg.prehdr"; rc=$?
ck "$rc" 0 "copying-before-header continuation: rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 37 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 37/37 paths...') "copying before any header stays silent but keeps the cumulative count"

{
  echo "these 0 paths will be fetched (0 bytes download, 0 bytes unpacked):"
  up_copies 120 1
} > "$TMP/upg.zero"
up_all "$TMP/upg.zero"; rc=$?
ck "$rc" 0 "zero-total with copying lines: rc=0"
ckf "$TMP/up.all.err" <(printf '  Fetching 0 path(s) (0 bytes download, 0 bytes unpacked)...\n') \
  "zero total prints the header and never a milestone"

{
  echo "these 37 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 36 1
  up_copies 1 1
} > "$TMP/upg.dup"
up_all "$TMP/upg.dup"; rc=$?
ck "$rc" 0 "duplicate copying lines: rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 37 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 37/37 paths...') "duplicate copying line is counted, never deduplicated"

{
  echo "these 600 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):"
  up_copies 500 1
  echo "building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'..."
  up_copies 100 501
} > "$TMP/upg.order"
up_all "$TMP/upg.order"; rc=$?
ck "$rc" 0 "interleaved N=600: rc=0"
ckf "$TMP/up.all.err" <(printf '%s\n' \
  '  Fetching 600 path(s) (1.0 MiB download, 2.0 MiB unpacked)...' \
  '  fetched 100/600 paths...' \
  '  fetched 200/600 paths...' \
  '  fetched 300/600 paths...' \
  '  fetched 400/600 paths...' \
  '  fetched 500/600 paths...' \
  '  building foo-1.0' \
  '  fetched 600/600 paths...') "interleaved N=600 building line sits between 500/600 and 600/600 (exact order)"
awk '/fetched 500\/600/{a=NR} /building foo-1\.0/{b=NR} /fetched 600\/600/{c=NR} END{exit !(a && b && c && a<b && b<c)}' "$TMP/up.all.err" \
  && ck ok ok "stream-order line numbers: 500/600 < building < 600/600" || ck "$(cat "$TMP/up.all.err")" order "N=600 line order"

step "upgrade progress R1/R2: warnings, errors, stdout sentinel, quiet default"
cat > "$TMP/upg.outwarn" <<'NIXERR'
unpacking 'https://example.org/nixpkgs.tar.gz' into the Git cache...
upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'
these 1 derivations will be built:
  /nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0
these 2 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):
  /nix/store/k4bzskch1ps0vms9xvnr28rb31rv8kn9-builder.pl
building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'...
warning: Found package 'foo', but it was not added from a flake, so it can't be checked for upgrades!
warning: Found package 'bar', but it was added from a locked flake reference so it can't be upgraded!
warning: Found some packages but none of them could be upgraded.
error: some transient error block that must not be live
error detail line
NIXERR
cat > "$TMP/upg.outwarn.expected.err" <<'EOF'
  Upgrading hello...
  Building 1 derivation(s)...
  Fetching 2 path(s) (1.0 MiB download, 2.0 MiB unpacked)...
  building foo-1.0
EOF
cat > "$TMP/upg.outwarn.expected.out" <<'EOF'
==> Upgrading all installed packages...
==> Upgrades applied:
  hello: old -> new
Some Nix packages ship .desktop files. Desktop launchers need one of:
  1) Log out and back in, or
  2) Restart your desktop shell / panel / launcher (see README).
EOF
up_all "$TMP/upg.outwarn"; rc=$?
ck "$rc" 0 "OUT warning fixture: rc=0"
ckf "$TMP/up.all.err" "$TMP/upg.outwarn.expected.err" "OUT warning fixture: exact stderr (live-mapped only; warnings/unpacking/error suppressed)"
ckf "$TMP/up.all.out" "$TMP/upg.outwarn.expected.out" "OUT warning fixture: exact stdout (summary intact, no error excerpt on rc=0)"

cat > "$TMP/upg.fail" <<'NIXERR'
unpacking 'https://example.org/nixpkgs.tar.gz' into the Git cache...
upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'
these 1 derivations will be built:
building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'...
these 2 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):
warning: Found package 'foo', but it was not added from a flake, so it can't be checked for upgrades!
error: transient early failure that must not be shown
transient detail
error: another earlier failure also hidden
more transient detail
error: Refusing to evaluate package 'bws-2.1.0' in /nix/store/xxx-source/pkgs/by-name/bw/bws/package.nix:68 because it has an unfree license ('unfree')
final detail one
final detail two
NIXERR
cat > "$TMP/upg.fail.expected.err" <<'EOF'
  Upgrading hello...
  Building 1 derivation(s)...
  building foo-1.0
  Fetching 2 path(s) (1.0 MiB download, 2.0 MiB unpacked)...
  error: Refusing to evaluate package 'bws-2.1.0' in /nix/store/xxx-source/pkgs/by-name/bw/bws/package.nix:68 because it has an unfree license ('unfree')
  final detail one
  final detail two
To manage these with nixpm, set NIXPM_ALLOW_UNFREE=true (or 1) in ~/.config/nixpm/config — see README.
=> nix profile upgrade failed (exit 7) — no upgrades were confirmed.
EOF
NIXPM_TEST_UPGRADE_FAIL=7 NIXPM_TEST_UPGRADE_FAIL_OUT="$TMP/upg.fail" up_all "$TMP/upg.fail"; rc=$?
ck "$rc" 7 "FAIL fixture: rc=nix's rc (7)"
ckf "$TMP/up.all.err" "$TMP/upg.fail.expected.err" "FAIL fixture: exact stderr = live-mapped + last error block once + hint + warn"
ckf "$TMP/up.all.out" <(printf '==> Upgrading all installed packages...\n') "FAIL fixture: exact stdout header only"
ck "$(grep -c 'error: Refusing to evaluate' "$TMP/up.all.err")" 1 "FAIL fixture: last error block excerpt appears exactly once"
grep -q 'transient early failure' "$TMP/up.all.err" && ck leak miss "earlier error block leaked" || ck ok ok "FAIL fixture: earlier error block not shown"
grep -q '^warning:' "$TMP/up.all.err" && ck leak miss "warning line leaked live" || ck ok ok "FAIL fixture: warning lines suppressed live"

printf '%s\n' "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" > "$TMP/upg.sent"
NIXPM_TEST_UPGRADE_STDOUT=SENTINEL NIXPM_TEST_VERSIONS="$TMP/upg.vers.hello" up_all "$TMP/upg.sent"; rc=$?
ck "$rc" 0 "stdout sentinel: rc=0"
grep -q 'SENTINEL' "$TMP/up.all.out" && ck leak miss "nix stdout sentinel leaked to stdout" || ck ok ok "nix stdout sentinel absent from stdout"
grep -q 'SENTINEL' "$TMP/up.all.err" && ck leak miss "nix stdout sentinel leaked to stderr" || ck ok ok "nix stdout sentinel absent from stderr"
grep -q 'hello: 1.0.0 -> 2.0.0' "$TMP/up.all.out" && ck ok ok "stdout sentinel: summary intact" || ck "$(cat "$TMP/up.all.out")" "summary" "sentinel summary"

step "upgrade progress R3/R4: heartbeat, targeted mode, orphan, default tick"
NIXPM_TEST_UPGRADE_SLEEP=3 NIXPM_UPGRADE_TICK_SECS=1 NIXPM_TEST_VERSIONS="$TMP/upg.vers.hello" up_all "$TMP/upg.hello"; rc=$?
ck "$rc" 0 "slow row (SLEEP=3 TICK=1): rc=0"
awk '/  Upgrading hello\.\.\./{u=NR} /  upgrading\.\.\. 1s$/{a=NR} /  upgrading\.\.\. 2s$/{b=NR} END{exit !(u && a && b && a<b)}' "$TMP/up.all.err" \
  && ck ok ok "slow row: ticker prints 1s then 2s on stderr in line order" \
  || ck "$(cat "$TMP/up.all.err")" "ticker" "slow row ticker order"
grep -q 'upgrading\.\.\.' "$TMP/up.all.out" && ck leak miss "ticker leaked to stdout" || ck ok ok "slow row: no ticker line on stdout"
NIXPM_TEST_UPGRADE_SLEEP=3 NIXPM_UPGRADE_TICK_SECS=1 NIXPM_TEST_VERSIONS="$TMP/upg.vers.hello" \
  NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 \
  NIXPM_TEST_UPGRADE_OUT="$TMP/upg.hello" run "$V2P" upgrade >"$TMP/upg.slow.comb" 2>&1
awk '/  upgrading\.\.\. 2s$/{t=NR} /==> Upgrades applied:/{s=NR} END{exit !(t && s && t<s)}' "$TMP/upg.slow.comb" \
  && ck ok ok "slow row: ticker precedes the summary line in combined capture" \
  || ck "$(cat "$TMP/upg.slow.comb")" "combined" "slow combined order"

NIXPM_TEST_UPGRADE_SLEEP=2 NIXPM_UPGRADE_TICK_SECS=1 NIXPM_TEST_UPGRADE_FAIL=7 up_all "$TMP/upg.hello"; rc=$?
ck "$rc" 7 "FAIL+sleep row: rc=7"
awk '/  upgrading\.\.\. 1s$/{t=NR} /  error: upgrade dry run exploded/{e=NR} /nix profile upgrade failed \(exit 7\)/{w=NR} END{exit !(t && e && w && t<e && e<w)}' "$TMP/up.all.err" \
  && ck ok ok "FAIL+sleep row: 1s ticker precedes the failure output on the FAIL branch" \
  || ck "$(cat "$TMP/up.all.err")" "fail-sleep" "FAIL+sleep order"

cat > "$TMP/upg.targeted" <<'NIXERR'
upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'
these 1 derivations will be built:
these 2 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):
building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'...
NIXERR
NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_TEST_UPGRADE_OUT="$TMP/upg.targeted" \
  NIXPM_TEST_UPGRADE_SLEEP=3 NIXPM_UPGRADE_TICK_SECS=1 \
  run "$V2P" upgrade hello >"$TMP/upg.t.out" 2>"$TMP/upg.t.err"; rc=$?
ck "$rc" 0 "targeted row: rc=0"
ck "$(grep -c 'Upgrading hello\.\.\.' <(cat "$TMP/upg.t.out" "$TMP/upg.t.err") || true)" 1 \
  "targeted row: Upgrading hello... appears exactly once across both streams (stdout header only)"
grep -q '^==> Upgrading hello\.\.\.$' "$TMP/upg.t.out" && ck ok ok "targeted row: header stays on stdout" || ck "$(cat "$TMP/upg.t.out")" header "targeted header"
grep -q '^  Upgrading hello\.\.\.$' "$TMP/upg.t.err" && ck leak miss "targeted row: upgrading-row live line not suppressed" || ck ok ok "targeted row: live upgrading-row line suppressed"
grep -q '^  Building 1 derivation(s)\.\.\.$' "$TMP/upg.t.err" && grep -q '^  Fetching 2 path(s) (1\.0 MiB download, 2\.0 MiB unpacked)\.\.\.$' "$TMP/upg.t.err" \
  && grep -q '^  building foo-1\.0$' "$TMP/upg.t.err" \
  && ck ok ok "targeted row: phase/building/fetch lines still live on stderr" \
  || ck "$(cat "$TMP/upg.t.err")" "targeted-live" "targeted live lines"
awk '/  upgrading\.\.\. 1s$/{a=NR} /  upgrading\.\.\. 2s$/{b=NR} END{exit !(a && b && a<b)}' "$TMP/upg.t.err" \
  && ck ok ok "targeted row: ticker 1s then 2s on stderr" || ck "$(cat "$TMP/upg.t.err")" "targeted-tick" "targeted ticker"

NIXPM_UPGRADE_TICK_SECS=1 up_all "$TMP/upg.hello"; rc=$?
ck "$rc" 0 "fast/orphan row: rc=0"
sleep 2
grep -q 'upgrading\.\.\.' "$TMP/up.all.err" && ck orphan miss "orphan ticker wrote after return" || ck ok ok "fast/orphan row: no ticker line in stderr 2s after return"

( unset NIXPM_UPGRADE_TICK_SECS; NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" NIXPM_MIN_INDEX_MEM_MB=0 \
    NIXPM_TEST_UPGRADE_OUT="$TMP/upg.hello" run "$V2P" upgrade ) >"$TMP/upg.def.out" 2>"$TMP/upg.def.err"; rc=$?
ck "$rc" 0 "default-tick row: rc=0"
grep -q 'upgrading\.\.\.' "$TMP/upg.def.err" && ck tick miss "unset tick printed a ticker line" || ck ok ok "default-tick row: unset NIXPM_UPGRADE_TICK_SECS prints no ticker line"
grep -q 'upgrading\.\.\.' "$TMP/upg.def.out" && ck leak miss "default ticker leaked stdout" || ck ok ok "default-tick row: no ticker line on stdout"

step "upgrade progress R2/R3: sourced live helper, raw capture, traps, validation"
(
  source "$TMP/helpers"
  set +e +u; set +o pipefail 2>/dev/null
  C_B=; C_RST=

  ck "$NIXPM_UPGRADE_TICK_SECS" 10 "config default materialises tick 10 when unset"
  env NIXPM_UPGRADE_TICK_SECS= bash -c "source \"$TMP/helpers\" >/dev/null 2>&1; printf '%s' \"\$NIXPM_UPGRADE_TICK_SECS\"" >"$TMP/tick.empty.out" 2>/dev/null
  ck "$(cat "$TMP/tick.empty.out")" 10 "empty NIXPM_UPGRADE_TICK_SECS resolves to 10 at config load"
  ck "$(_upgrade_tick_secs 1)" 1 "tick validator: 1 stays 1"
  ck "$(_upgrade_tick_secs 15)" 15 "tick validator: 15 stays 15"
  ck "$(_upgrade_tick_secs 007)" 7 "tick validator: leading zeros normalised"
  for bad in '' 0 -5 abc 10x ' 10'; do
    ck "$(_upgrade_tick_secs "$bad")" 10 "tick validator: '${bad:-<empty>}' falls back to 10"
  done

  # Observe the raw capture temp before production removes it (rm interceptor,
  # no production seam): copy any temp from the dedicated TMPDIR first.
  updir="$TMP/upobs"; mkdir -p "$updir"; rawcap="$TMP/upraw.captured"
  rm() {
    local a
    for a in "$@"; do
      if [[ -f "$a" && "$a" == "$updir"/* ]]; then command cp -f "$a" "$rawcap"; fi
    done
    command rm "$@"
  }
  live(){ # $1 sumfile, $2 mode, $3 fixture; env prefixes come from the caller
    local sum="$1" mode="$2" fx="$3"
    TMPDIR="$updir" PATH="$TMP/shim:$NONIXPATH" NIXPM_TEST_UPGRADE_OUT="$fx" \
      _upgrade_run_v2_live "$sum" "$mode" _nix_x profile upgrade --all \
      >"$TMP/up.src.out" 2>"$TMP/up.src.err"
  }

  # no-newline tail: raw byte-identical, final live line emitted, summary row
  printf '%s\n' \
    "unpacking 'https://example.org/nixpkgs.tar.gz' into the Git cache..." \
    "these 1 derivations will be built:" \
    "building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'..." > "$TMP/fix.nonl"
  printf '%s' "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'" >> "$TMP/fix.nonl"
  : > "$TMP/sum.nonl"; command rm -f "$rawcap"
  live "$TMP/sum.nonl" all "$TMP/fix.nonl"; rc=$?
  ck "$rc" 0 "no-newline fixture: rc=0"
  if [[ -f "$rawcap" ]]; then ckf "$rawcap" "$TMP/fix.nonl" "no-newline fixture: raw capture byte-identical to fixture (cmp)"
  else ck missing captured "no-newline fixture: raw capture was not observed"; fi
  ckf "$TMP/up.src.err" <(printf '%s\n' \
    '  Building 1 derivation(s)...' \
    '  building foo-1.0' \
    '  Upgrading hello...') "no-newline fixture: live view emits the final unterminated Upgrading line"
  ck "$(PATH="$TMP/shim:$NONIXPATH" _v2_upgrade_summary "$TMP/sum.nonl")" "hello: old -> new" \
    "no-newline fixture: summary renders the final upgrading row"
  ck "$(find "$updir" -mindepth 1 | wc -l | tr -d ' ')" 0 "no-newline fixture: temp raw file removed"

  # newline-terminated multi-line fixture: raw cmp, mapped lines present, unmatched absent
  cat > "$TMP/fix.nl" <<'NIXERR'
unpacking 'https://example.org/nixpkgs.tar.gz' into the Git cache...
these 2 derivations will be built:
building '/nix/store/2jh9r3ra2lkw7v8a4lmp7mrki61zgall-foo-1.0.drv'...
building '/nix/store/k4bzskch1ps0vms9xvnr28rb31rv8kn9-builder.pl.drv'...
these 37 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):
  /nix/store/k4bzskch1ps0vms9xvnr28rb00000005-listed
warning: Found package 'foo', but it was not added from a flake, so it can't be checked for upgrades!
unmatched chatter line
NIXERR
  cat > "$TMP/fix.nl.expected" <<'EOF'
  Building 2 derivation(s)...
  building foo-1.0
  building builder.pl
  Fetching 37 path(s) (1.0 MiB download, 2.0 MiB unpacked)...
EOF
  : > "$TMP/sum.nl"; command rm -f "$rawcap"
  live "$TMP/sum.nl" all "$TMP/fix.nl"; rc=$?
  ck "$rc" 0 "newline fixture: rc=0"
  if [[ -f "$rawcap" ]]; then ckf "$rawcap" "$TMP/fix.nl" "newline fixture: raw capture byte-identical to fixture (cmp)"
  else ck missing captured "newline fixture: raw capture was not observed"; fi
  ckf "$TMP/up.src.err" "$TMP/fix.nl.expected" "newline fixture: all live-mapped lines present, unmatched lines absent live"

  # large-volume (>=2,000 unique lines): catches early-exit filter/SIGPIPE
  {
    printf '%s\n' "upgrading 'legacyPackages.x86_64-linux.hello' from flake 'https://example/old' to 'https://example/new'"
    i=1; while (( i <= 2000 )); do
      printf "unpacking 'https://example.org/cache-%04d.tar.zst' into the Git cache...\n" "$i"
      i=$((i + 1))
    done
    printf '%s\n' "upgrading 'legacyPackages.x86_64-linux.final' from flake 'https://example/old' to 'https://example/new'"
  } > "$TMP/fix.large"
  ck "$(LC_ALL=C sort -u "$TMP/fix.large" | wc -l | tr -d ' ')" 2002 "large fixture is 2,002 unique lines"
  : > "$TMP/sum.large"; command rm -f "$rawcap"
  NIXPM_TEST_UPGRADE_FAIL=7 NIXPM_TEST_UPGRADE_FAIL_OUT="$TMP/fix.large" live "$TMP/sum.large" all "$TMP/fix.large"; rc=$?
  ck "$rc" 7 "large-volume fixture: rc is nix's rc (7), not the filter/pipeline status"
  if [[ -f "$rawcap" ]]; then ckf "$rawcap" "$TMP/fix.large" "large-volume fixture: raw capture byte-identical (no SIGPIPE truncation)"
  else ck missing captured "large-volume fixture: raw capture was not observed"; fi
  ck "$(tail -n 1 "$TMP/up.src.err")" "  Upgrading final..." "large-volume fixture: final live line present"
  ck "$(head -n 1 "$TMP/up.src.err")" "  Upgrading hello..." "large-volume fixture: first live line present"

  # nix stdout sentinel does not reach the raw capture either
  : > "$TMP/sum.sent"; command rm -f "$rawcap"
  NIXPM_TEST_UPGRADE_STDOUT=SENTINEL live "$TMP/sum.sent" all "$TMP/upg.sent"; rc=$?
  ck "$rc" 0 "sourced stdout sentinel: rc=0"
  if [[ -f "$rawcap" ]]; then ckf "$rawcap" "$TMP/upg.sent" "sourced stdout sentinel: raw capture byte-identical to fixture (nix stdout not merged)"
  else ck missing captured "sourced stdout sentinel: raw capture was not observed"; fi
  ckf "$TMP/up.src.err" <(printf '  Upgrading hello...\n') "sourced stdout sentinel: only mapped stderr line emitted"

  # invalid SLEEP values fall back to 0: raw/stderr show no sleep diagnostic
  for slp in '' -2 abc; do
    : > "$TMP/sum.slp"; command rm -f "$rawcap"
    NIXPM_TEST_UPGRADE_SLEEP="$slp" live "$TMP/sum.slp" all "$TMP/fix.nl"; rc=$?
    ck "$rc" 0 "invalid SLEEP '${slp:-<empty>}': rc=0"
    if [[ -f "$rawcap" ]]; then ckf "$rawcap" "$TMP/fix.nl" "invalid SLEEP '${slp:-<empty>}': no sleep diagnostic in raw capture"
    else ck missing captured "invalid SLEEP '${slp:-<empty>}': raw capture was not observed"; fi
    ckf "$TMP/up.src.err" "$TMP/fix.nl.expected" "invalid SLEEP '${slp:-<empty>}': clean stderr"
  done

  # invalid TICK falls back to 10 (runtime: SLEEP=2 with TICK=abc emits no 1s tick/no arithmetic error)
  : > "$TMP/sum.tick"; command rm -f "$rawcap"
  NIXPM_UPGRADE_TICK_SECS=abc NIXPM_TEST_UPGRADE_SLEEP=2 live "$TMP/sum.tick" all "$TMP/fix.nl"; rc=$?
  ck "$rc" 0 "invalid TICK runtime probe: rc=0"
  ckf "$TMP/up.src.err" "$TMP/fix.nl.expected" "invalid TICK abc falls back to 10 (SLEEP=2: no 1s ticker, no arithmetic diagnostic)"
  grep -qE 'division|arithmetic|syntax error|sleep:' "$TMP/up.src.err" && ck diag miss "invalid TICK emitted an arithmetic/sleep diagnostic" || ck ok ok "invalid TICK/SLEEP emit no sleep/arithmetic diagnostic"

  # default-quiet row: _upgrade_run_v2 leaves stderr empty even with SLEEP/TICK set
  : > "$TMP/sum.quiet"; command rm -f "$rawcap"
  NIXPM_TEST_UPGRADE_SLEEP=2 NIXPM_UPGRADE_TICK_SECS=1 TMPDIR="$updir" PATH="$TMP/shim:$NONIXPATH" \
    NIXPM_TEST_UPGRADE_OUT="$TMP/upg.sent" _upgrade_run_v2 "$TMP/sum.quiet" _nix_x profile upgrade --all \
    >"$TMP/up.quiet.out" 2>"$TMP/up.quiet.err"; rc=$?
  ck "$rc" 0 "default-quiet row: rc=0"
  ck "$(wc -c < "$TMP/up.quiet.out" | tr -d ' ')" 0 "default-quiet row: no stdout"
  ck "$(wc -c < "$TMP/up.quiet.err" | tr -d ' ')" 0 "default-quiet row: zero stderr with SLEEP=2 TICK=1 (no ticker)"
  ck "$(grep -c '^upgrading ' "$TMP/sum.quiet" || true)" 1 "default-quiet row: summary capture still works"

  # trap cleanup in _upgrade_run_v2_live's own scope
  ck "$(trap -p RETURN INT TERM)" "" "trap table empty before live helper"
  : > "$TMP/sum.trap"; command rm -f "$rawcap"
  NIXPM_UPGRADE_TICK_SECS=1 live "$TMP/sum.trap" all "$TMP/upg.sent"; rc=$?
  ck "$rc" 0 "trap-clear row: fast live call rc=0"
  ck "$(trap -p RETURN INT TERM)" "" "trap -p RETURN INT TERM is empty after _upgrade_run_v2_live returns"
  ck "$(find "$updir" -mindepth 1 | wc -l | tr -d ' ')" 0 "trap-clear row: temp raw file removed"
) 2>/dev/null

r="$(run "$NONIXPATH" help 2>&1)"
printf '%s\n' "$r" | grep -q 'NIXPM_ALLOW_UNFREE' \
  && ck ok ok "help Configuration block lists the unfree knob" || ck miss ok "help unfree knob"

step "issue #17: NIXPM_ALLOW_UNFREE grammar through the CLI"
: > "$TMP/log"
r="$(NIXPM_ALLOW_UNFREE=tru NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello neovim 2>&1)"; rc=$?
ck "$rc" 0 "tru: treated as off, installs succeed"
ck "$(printf '%s\n' "$r" | grep -c 'NIXPM_ALLOW_UNFREE=tru not recognised; treating as off')" 1 \
  "tru: exactly one warning naming the bad value, even across two packages"
printf '%s\n' "$r" | awk '/not recognised/{w=NR} /Installing hello/{i=NR} END { exit !(w && i && w<i) }' \
  && ck ok ok "tru: the warning precedes the first install (pins the hoisted install-entry call)" \
  || ck "$r" "warn-order" "warning order vs install"
ck "$(grep -c 'profile install' "$TMP/log")" 2 "tru: the second package still installed after the warning"
ck "$(grep -c -- '--impure' "$TMP/log")" 0 "tru: no nix call got --impure"
grep -qx "$NIXPREFIX profile install nixpkgs#hello" "$TMP/log" \
  && grep -qx "$NIXPREFIX profile install nixpkgs#neovim" "$TMP/log" \
  && ck ok ok "tru: both installs used the exact off argv" || ck "$(cat "$TMP/log")" off-lines "tru install argv"
ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=<unset>' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
  "tru: every nix call ran without NIXPKGS_ALLOW_UNFREE"
: > "$TMP/log"
r="$(NIXPM_ALLOW_UNFREE=YES NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello neovim 2>&1)"; rc=$?
ck "$rc" 0 "YES: installs succeed"
ck "$(printf '%s\n' "$r" | grep -c 'not recognised')" 0 "YES: no warning"
grep -qx "$NIXPREFIX profile install nixpkgs#hello --impure" "$TMP/log" \
  && grep -qx "$NIXPREFIX profile install nixpkgs#neovim --impure" "$TMP/log" \
  && ck ok ok "YES: both installs appended --impure" || ck "$(cat "$TMP/log")" on-lines "YES install argv"
grep -A1 -xF "$NIXPREFIX profile install nixpkgs#hello --impure" "$TMP/log" | grep -qx 'env NIXPKGS_ALLOW_UNFREE=1' \
  && grep -A1 -xF "$NIXPREFIX profile install nixpkgs#neovim --impure" "$TMP/log" | grep -qx 'env NIXPKGS_ALLOW_UNFREE=1' \
  && ck ok ok "YES: every install call saw NIXPKGS_ALLOW_UNFREE=1" || ck "$(cat "$TMP/log")" env1 "YES install env"
for v in '' false no 0 off; do
  : > "$TMP/log"
  r="$(NIXPM_ALLOW_UNFREE="$v" NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$TMP/plist" run "$V2P" install hello 2>&1)"; rc=$?
  ck "$rc" 0 "value '${v:-<empty>}': rc=0"
  ck "$(printf '%s\n' "$r" | grep -c 'not recognised')" 0 "value '${v:-<empty>}': silent off"
  grep -qx "$NIXPREFIX profile install nixpkgs#hello" "$TMP/log" \
    && ck ok ok "value '${v:-<empty>}': exact off argv" || ck "$(cat "$TMP/log")" off-line "value '${v:-<empty>}' argv"
  ck "$(grep -c 'env NIXPKGS_ALLOW_UNFREE=<unset>' "$TMP/log")" "$(grep -c '^nix ' "$TMP/log")" \
    "value '${v:-<empty>}': no allow var reached nix"
done


: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" info nosuchpkg 2>&1)"; rc=$?
ck "$rc" 1 "v2 info missing pkg rc=1"
ck "$(grep -c 'eval' "$TMP/log")" 1 "v2 info tries EXACTLY ONE eval (channel fallback skipped)"
v1calls && ck "$(cat "$TMP/log")" "no-v1calls" "v2 info makes ZERO nix-env/nix-channel calls" || ck ok ok "no nix-env last resort on v2"

# Path-install shape: elements keyed by NAME with only
# {active,priority,storePaths} — no name/attrPath/originalUrl fields. This is
# NOT the flake shape; issue #18's raw-attrPath display hid behind exactly
# that mix-up.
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

# ===== issue #18: v2 list/apps display (card rev 11) =====
# The fixtures below deliberately pin DIFFERENT `nix profile list --json`
# shapes: a flake element (key + attrPath, no name), a path install (key
# only), numeric index keys, and a converted profile. The old suite pinned
# one shape, which is how the raw-attrPath display survived green.
v2l(){ NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$1" run "$V2P" list 2>&1; }
v2a(){ NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST="$1" run "$V2P" apps 2>&1; }

step "issue #18: v2 list — display name chain"
cat > "$TMP/plist.flake" <<'EOF'
{"version":3,"elements":{"filelight":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.kdePackages.filelight","originalUrl":"flake:nixpkgs","storePaths":["/nix/store/aaaafilelight-26.08.3"]},"hello":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.hello","originalUrl":"flake:nixpkgs","storePaths":["/nix/store/bbbbhello-2.12.1"]}}}
EOF
: > "$TMP/log"
r="$(v2l "$TMP/plist.flake")"; rc=$?
ck "$rc" 0 "flake-shape list rc=0"
printf '%s\n' "$r" | grep -qE '^  kdePackages\.filelight +26\.08\.3$' \
  && ck ok ok "qualified name column: kdePackages.filelight at its version" \
  || ck "$r" "qualified" "qualified display name"
printf '%s\n' "$r" | grep -q 'x86_64-linux' \
  && ck "$r" "no-raw-attrpath" "raw attrPath leaked into the output" \
  || ck ok ok "no x86_64-linux anywhere in the output"
printf '%s\n' "$r" | grep -qE '^  hello +2\.12\.1$' \
  && ck ok ok "plain attrPath tail renders as the name" || ck "$r" "hello" "hello row"
ck "$(grep -c 'profile list --json' "$TMP/log")" 1 "list reads profile list --json exactly once"

cat > "$TMP/plist.hashref" <<'EOF'
{"version":3,"elements":{"hello":{"active":true,"priority":5,"attrPath":"nixpkgs#legacyPackages.x86_64-linux.hello","storePaths":["/nix/store/bbbbhello-2.12.1"]}}}
EOF
r="$(v2l "$TMP/plist.hashref")"
printf '%s\n' "$r" | grep -qE '^  hello +2\.12\.1$' \
  && ck ok ok "flake-ref attrPath: # prefix dropped, then the output prefix" \
  || ck "$r" "hash-ref" "flake-ref branch"
printf '%s\n' "$r" | grep -q 'nixpkgs#' \
  && ck "$r" "no-flake-ref" "raw flake-ref prefix leaked" || ck ok ok "flake-ref prefix never displayed"

cat > "$TMP/plist.prec" <<'EOF'
{"version":3,"elements":{"orig":{"active":true,"priority":5,"name":"renamed","attrPath":"legacyPackages.x86_64-linux.original","storePaths":["/nix/store/ccccc-1.0"]}}}
EOF
r="$(v2l "$TMP/plist.prec")"
printf '%s\n' "$r" | grep -qE '^  original +1\.0$' \
  && ck ok ok "attrPath beats a non-empty name field" || ck "$r" "original" "attrPath precedence"
printf '%s\n' "$r" | grep -q 'renamed' \
  && ck "$r" "no-name-wins" "name field shadowed attrPath" || ck ok ok "name field does not shadow attrPath"

cat > "$TMP/plist.pathinst" <<'EOF'
{"version":3,"elements":{"age":{"active":true,"priority":5,"storePaths":["/nix/store/aaaaage-1.2.1"]}}}
EOF
r="$(v2l "$TMP/plist.pathinst")"
printf '%s\n' "$r" | grep -qE '^  age +1\.2\.1$' \
  && ck ok ok "path install displays its element key (age)" || ck "$r" "age" "path-install display"

cat > "$TMP/plist.emptyattr" <<'EOF'
{"version":3,"elements":{"k1":{"active":true,"priority":5,"name":"namedfallback","attrPath":"","storePaths":["/nix/store/ddddf-1.0"]}}}
EOF
r="$(v2l "$TMP/plist.emptyattr")"
printf '%s\n' "$r" | grep -qE '^  namedfallback +1\.0$' \
  && ck ok ok "empty attrPath string falls through to name" || ck "$r" "namedfallback" "empty-attrPath fallback"

cat > "$TMP/plist.postempty" <<'EOF'
{"version":3,"elements":{"postempty":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.","storePaths":["/nix/store/eeeeg-1.0"]}}}
EOF
r="$(v2l "$TMP/plist.postempty")"
printf '%s\n' "$r" | grep -qE '^  postempty +1\.0$' \
  && ck ok ok "attrPath stripped to nothing falls through to the key" || ck "$r" "postempty" "post-transform-empty fallback"

cat > "$TMP/plist.noprefix" <<'EOF'
{"version":3,"elements":{"req":{"active":true,"priority":5,"attrPath":"python3Packages.requests","storePaths":["/nix/store/fffff-2.0"]}}}
EOF
r="$(v2l "$TMP/plist.noprefix")"
printf '%s\n' "$r" | grep -qE '^  python3Packages\.requests +2\.0$' \
  && ck ok ok "non-prefixed attrPath displays whole (python3Packages.requests)" \
  || ck "$r" "no-prefix" "non-prefixed attrPath"

step "issue #18: v2 list — sort, padding, numeric index column"
cat > "$TMP/plist.pad" <<'EOF'
{"version":3,"elements":{"vllm":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.python313Packages.vllm","storePaths":["/nix/store/aaaavllm-0.32.0"]},"llama-cpp":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.llama-cpp","storePaths":["/nix/store/bbbllamacpp-5000"]},"gearlever":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.gearlever","storePaths":["/nix/store/cccgearlever-4.6.2"]},"filelight":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.kdePackages.filelight","storePaths":["/nix/store/ddddfilelight-26.08.3"]}}}
EOF
: > "$TMP/log"
r="$(v2l "$TMP/plist.pad")"; rc=$?
ck "$rc" 0 "padding fixture list rc=0"
printf '%s\n' "$r" | awk '/^  / { if (substr($0,28,1) !~ /[0-9]/) bad=1 } END { exit bad }' \
  && ck ok ok "version starts at column 28 (24-wide name field + one separator)" \
  || ck "$r" "col28" "column-28 pin"
printf '%s\n' "$r" | awk '/^  gearlever /{g=NR} /^  kdePackages\.filelight /{k=NR} /^  llama-cpp /{l=NR} /^  python313Packages\.vllm /{v=NR} END { exit !(g && k && l && v && g<k && k<l && l<v) }' \
  && ck ok ok "sorted by display name despite payload order (gearlever < kdePackages.filelight < llama-cpp < ...vllm)" \
  || ck "$r" "sorted" "display-name sort"
ck "$(grep -c 'profile list --json' "$TMP/log")" 1 "padding run reads profile list --json exactly once"
ck "$(printf '%s\n' "$r" | grep -c '^==> Installed Nix packages')" 1 "v2 list header printed exactly once"

cat > "$TMP/plist.empty.pad" <<'EOF'
{"version":3,"elements":{"ghostwithlongname":{"active":true,"priority":5,"storePaths":[]},"hi":{"active":true,"priority":5,"storePaths":[]},"filelight":{"active":true,"priority":5,"storePaths":["/nix/store/aaaafilelight-26.08.3"]}}}
EOF
r="$(v2l "$TMP/plist.empty.pad")"
printf '%s\n' "$r" | grep -qxF '  ghostwithlongname' \
  && ck ok ok "empty storePath row prints the name bare (ghostwithlongname)" || ck "$r" "ghost" "unpadded long row"
printf '%s\n' "$r" | grep -qxF '  hi' \
  && ck ok ok "empty storePath row has no version field or trailing space" || ck "$r" "hi" "unpadded short row"
printf '%s\n' "$r" | grep -qE '^  filelight {3}26\.08\.3$' \
  && ck ok ok "unpadded rows are excluded from the padding width (filelight keeps 3 spaces)" \
  || ck "$r" "width-exclusion" "padding width excludes empty-storePath rows"

cat > "$TMP/plist-num" <<'EOF'
{"version":1,"elements":{"9223372036854775807":{"active":true,"name":"hello2","storePaths":["/nix/store/aaaahello2-1.0","/nix/store/bbbbhello2-1.0-man"]},"3221225472":{"active":true,"name":"neovim","storePaths":["/nix/store/cccneovim-0.10.0"]},"777":{"active":true,"storePaths":["/nix/store/ddddd-9.9"]},"python313Packages.vllm":{"active":true,"attrPath":"legacyPackages.x86_64-linux.python313Packages.vllm","storePaths":["/nix/store/eeeevllm-0.32.0"]}}}
EOF
r="$(v2l "$TMP/plist-num")"; rc=$?
ck "$rc" 0 "numeric-key fixture rc=0"
printf '%s\n' "$r" | grep -qF 'Installed Nix packages (4):' \
  && ck ok ok "header counts ELEMENTS (4), not storePaths (5)" || ck "$r" "count-4" "element count"
printf '%s\n' "$r" | grep -qE '^  9223372036854775807 {2}hello2 +1\.0$' \
  && ck ok ok "19-digit index keeps its own width: exactly two spaces before the name" \
  || ck "$r" "index-width" "index width from numeric keys only"
printf '%s\n' "$r" | awk '$1=="3221225472"{ok=($2=="neovim")} END { exit !ok }' \
  && ck ok ok "numeric row carries key then display name" || ck "$r" "num-cols" "numeric columns"
printf '%s\n' "$r" | awk '$1=="777"{ok=($2=="?")} END { exit !ok }' \
  && ck ok ok "unnamed numeric element renders '?'" || ck "$r" "num-?" "numeric fallback"
printf '%s\n' "$r" | awk '$1=="python313Packages.vllm"{ok=($2=="0.32.0")} END { exit !ok }' \
  && ck ok ok "string-key row still shares the same pipeline" || ck "$r" "str-cols" "string row columns"
printf '%s\n' "$r" | awk '/^  / && $1 ~ /^[0-9]+$/ { p=index($0,$NF); if (f=="") f=p; else if (p!=f) bad=1 } END { exit bad }' \
  && ck ok ok "numeric-row version columns align with each other" || ck "$r" "num-align" "numeric alignment"

cat > "$TMP/plist-small" <<'EOF'
{"version":1,"elements":{"1":{"active":true,"name":"one","storePaths":["/nix/store/aaaone-1.0"]},"2":{"active":true,"name":"two","storePaths":["/nix/store/bbbtwo-2.0"]},"3":{"active":true,"name":"three","storePaths":["/nix/store/cccthree-3.0"]}}}
EOF
r="$(v2l "$TMP/plist-small")"
printf '%s\n' "$r" | grep -qF 'Installed Nix packages (3):' \
  && ck ok ok "small-index fixture header (3):" || ck "$r" "count-3" "small-index count"
printf '%s\n' "$r" | grep -qE '^  1 {5}[^ ]' \
  && ck ok ok "index field floors at 4 wide (five spaces after '1')" || ck "$r" "index-floor" "4-wide index floor"

cat > "$TMP/plist.mixedcase" <<'EOF'
{"version":3,"elements":{"OpenTabletDriver":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.OpenTabletDriver","storePaths":["/nix/store/aaaotd-0.6.8.1"]},"ninja":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.ninja","storePaths":["/nix/store/bbbninja-1.13.1"]},"fopen":{"active":true,"priority":5,"attrPath":"legacyPackages.x86_64-linux.fopen","storePaths":["/nix/store/cccfopen-1.0"]}}}
EOF
r="$(v2l "$TMP/plist.mixedcase")"
printf '%s\n' "$r" | awk '/^  OpenTabletDriver /{o=NR} /^  ninja /{n=NR} END { exit !(o && n && n<o) }' \
  && ck ok ok "list sort is case-insensitive: OpenTabletDriver after ninja despite payload order" \
  || ck "$r" "list-case-sort" "list mixed-case sort"
printf '%s\n' "$r" | awk '/^  /{if (!first) first=$1} END { exit !(first=="fopen") }' \
  && ck ok ok "payload-first OpenTabletDriver is not the first rendered row" \
  || ck "$r" "not-first" "payload order leaked into the list"

step "issue #18: v2 apps — rows, suffixes, dedupe, sort"
mkdir -p "$TMP/apps1"
mkdir -p "$TMP/apps1/store-filelight/share/applications"
: > "$TMP/apps1/store-filelight/share/applications/org.kde.filelight.desktop"
: > "$TMP/apps1/store-filelight/share/applications/it.mijorus.gearlever.desktop"
printf '%s\n' "{\"version\":3,\"elements\":{\"kdesuite\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/apps1/store-filelight\"]}}}" > "$TMP/plist.apps1"
: > "$TMP/log"
r="$(v2a "$TMP/plist.apps1")"; rc=$?
ck "$rc" 0 "apps exact-rows rc=0"
printf '%s\n' "$r" | grep -qxF '  filelight   org.kde.filelight' \
  && ck ok ok "exact apps row, id column derived from the payload max" || ck "$r" "apps-row-1" "apps exact row"
printf '%s\n' "$r" | grep -qxF '  gearlever   it.mijorus.gearlever' \
  && ck ok ok "second exact apps row" || ck "$r" "apps-row-2" "apps second row"
ck "$(printf '%s\n' "$r" | grep -c '^==> Apps:')" 1 "v2 apps header printed exactly once"
ck "$(printf '%s\n' "$r" | grep -c '^==> Installed packages with')" 0 "v1 apps header never leaks on v2"
ck "$(grep -c 'profile list --json' "$TMP/log")" 1 "apps reads profile list --json exactly once"

mkdir -p "$TMP/apps6/store/share/applications"
for i in one two three four five six; do : > "$TMP/apps6/store/share/applications/org.example.$i.desktop"; done
printf '%s\n' "{\"version\":3,\"elements\":{\"sixpkg\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/apps6/store\"]}}}" > "$TMP/plist.apps6"
r="$(v2a "$TMP/plist.apps6")"
ck "$(printf '%s\n' "$r" | grep -c '^  ')" 6 "one line per app: the 5-entry cap is gone"

mkdir -p "$TMP/appsnull/store-a/share/applications" "$TMP/appsnull/store-b/share/applications"
: > "$TMP/appsnull/store-a/share/applications/com.foo.bar.desktop"
: > "$TMP/appsnull/store-b/share/applications/net.baz.bar.desktop"
printf '%s\n' "{\"version\":1,\"elements\":{\"com.foo.bar\":{\"active\":true,\"name\":null,\"attrPath\":null,\"storePaths\":[\"$TMP/appsnull/store-a\"]},\"12345\":{\"active\":true,\"storePaths\":[\"$TMP/appsnull/store-b\"]}}}" > "$TMP/plist.appsnull"
r="$(v2a "$TMP/plist.appsnull")"
printf '%s\n' "$r" | grep -qE '^  bar +net\.baz\.bar \(\?\)$' \
  && ck ok ok "numeric-key owner with no name renders the (?) suffix" || ck "$r" "apps-?" "apps (?) suffix"
printf '%s\n' "$r" | grep -qE '^  bar +com\.foo\.bar \(com\.foo\.bar\)$' \
  && ck ok ok "string-key owner with no name renders its key in the suffix" || ck "$r" "apps-key-suffix" "apps key suffix"

mkdir -p "$TMP/appsq/store-a/share/applications" "$TMP/appsq/store-b/share/applications"
: > "$TMP/appsq/store-a/share/applications/org.kde.kdePackages.qttools.desktop"
: > "$TMP/appsq/store-b/share/applications/org.kde.qttools.desktop"
printf '%s\n' "{\"version\":3,\"elements\":{\"qttoolspkg\":{\"active\":true,\"priority\":5,\"attrPath\":\"legacyPackages.x86_64-linux.kdePackages.qttools\",\"storePaths\":[\"$TMP/appsq/store-a\"]},\"qttools2\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/appsq/store-b\"]}}}" > "$TMP/plist.appsq"
r="$(v2a "$TMP/plist.appsq")"
printf '%s\n' "$r" | grep -qE '\(kdePackages\.qttools\)$' \
  && ck ok ok "attrPath owner suffix is the displayed package name" || ck "$r" "qttools-suffix" "attrPath suffix"
printf '%s\n' "$r" | grep -qE '\(qttools2\)$' \
  && ck ok ok "key-only owner suffix is its element key" || ck "$r" "qttools2-suffix" "key suffix"

mkdir -p "$TMP/appsdup/zeta/share/applications" "$TMP/appsdup/alpha/share/applications" "$TMP/appsdup/other/share/applications"
: > "$TMP/appsdup/zeta/share/applications/org.example.dup.desktop"
: > "$TMP/appsdup/alpha/share/applications/org.example.dup.desktop"
: > "$TMP/appsdup/other/share/applications/net.other.dup.desktop"
printf '%s\n' "{\"version\":3,\"elements\":{\"zeta-pkg\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/appsdup/zeta\"]},\"alpha-pkg\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/appsdup/alpha\"]},\"com.other\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/appsdup/other\"]}}}" > "$TMP/plist.appsdup"
r="$(v2a "$TMP/plist.appsdup")"
ck "$(printf '%s\n' "$r" | grep -c '^  dup ')" 2 "identical desktop id deduped to one row (2 rows total)"
printf '%s\n' "$r" | grep -qE '^  dup +org\.example\.dup \(zeta-pkg\)$' \
  && ck ok ok "dedupe keeps the FIRST owner in payload order (zeta-pkg)" || ck "$r" "dedupe-owner" "dedupe owner"
printf '%s\n' "$r" | grep -q '(alpha-pkg)' \
  && ck "$r" "no-alpha" "alpha-pkg survived the id dedupe" || ck ok ok "dropped duplicate never names its owner"
ck "$(printf '%s\n' "$r" | grep -c 'Skipping duplicate')" 0 "the old 'Skipping duplicate' info line is gone"
printf '%s\n' "$r" | awk '/^  dup +net\.other\.dup /{n=NR} /^  dup +org\.example\.dup /{o=NR} END { exit !(n && o && n<o) }' \
  && ck ok ok "apps rows sorted by name then id (net.other.dup before org.example.dup)" || ck "$r" "apps-sort" "apps row order"
ck "$(printf '%s\n' "$r" | grep -c '^==> Apps:')" 1 "v2 apps header printed exactly once (dedupe run)"
ck "$(printf '%s\n' "$r" | grep -c '^==> Installed packages with')" 0 "v1 apps header never leaks (dedupe run)"

mkdir -p "$TMP/apps2out/empty" "$TMP/apps2out/store/share/applications"
: > "$TMP/apps2out/store/share/applications/org.example.twoout.desktop"
printf '%s\n' "{\"version\":3,\"elements\":{\"twooutpkg\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/apps2out/empty\",\"$TMP/apps2out/store\"]}}}" > "$TMP/plist.apps2out"
r="$(v2a "$TMP/plist.apps2out")"
printf '%s\n' "$r" | grep -qE '^  twoout +org\.example\.twoout$' \
  && ck ok ok "all storePaths of an element are still scanned (second one here)" || ck "$r" "two-outputs" "multi-storePath scan"

mkdir -p "$TMP/appsemptyname/store/share/applications"
: > "$TMP/appsemptyname/store/share/applications/foo..desktop"
printf '%s\n' "{\"version\":3,\"elements\":{\"oddid\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/appsemptyname/store\"]}}}" > "$TMP/plist.appsemptyname"
r="$(v2a "$TMP/plist.appsemptyname")"; rc=$?
ck "$rc" 0 "apps survives a desktop id whose last dot segment is empty (rc=0)"
printf '%s\n' "$r" | grep -qxF '  foo.   foo.' \
  && ck ok ok "empty last segment falls back to the id; the row still renders" || ck "$r" "empty-segment" "empty last segment row"

mkdir -p "$TMP/appsmix/store/share/applications"
: > "$TMP/appsmix/store/share/applications/com.github.OpenTabletDriver.desktop"
: > "$TMP/appsmix/store/share/applications/it.mijorus.gearlever.desktop"
printf '%s\n' "{\"version\":3,\"elements\":{\"mixpkg\":{\"active\":true,\"priority\":5,\"storePaths\":[\"$TMP/appsmix/store\"]}}}" > "$TMP/plist.appsmix"
r="$(v2a "$TMP/plist.appsmix")"
printf '%s\n' "$r" | awk '/^  OpenTabletDriver /{o=NR} /^  gearlever /{g=NR} END { exit !(o && g && g<o) }' \
  && ck ok ok "apps sort is case-insensitive: gearlever before OpenTabletDriver" || ck "$r" "apps-case-sort" "apps mixed-case sort"

step "issue #18: v2 list/apps — failed read and empty profile"
printf '%s\n' '{"version":3,"elements":{}}' > "$TMP/plist.emptyprof"
r="$(v2l "$TMP/plist.emptyprof")"; rc=$?
ck "$rc" 0 "successful empty profile: list rc=0"
printf '%s\n' "$r" | grep -qF 'Installed Nix packages (0):' \
  && ck ok ok "successful empty profile prints (0):" || ck "$r" "zero" "empty profile header"
r="$(v2a "$TMP/plist.emptyprof")"; rc=$?
ck "$rc" 0 "successful empty profile: apps rc=0"
printf '%s\n' "$r" | grep -q '^==> Apps:' \
  && ck ok ok "empty apps still prints the Apps: header" || ck "$r" "apps-header" "Apps header"
printf '%s\n' "$r" | grep -q 'No installed Nix packages ship .desktop files.' \
  && ck ok ok "empty apps keeps the existing warn" || ck "$r" "apps-warn" "apps warn"

r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST_FAIL=1 run "$V2P" list 2>"$TMP/e.list")"; rc=$?
[[ $rc -ne 0 ]] && ck nonzero nonzero "failing list read: rc != 0 (got $rc)" || ck "$rc" nonzero "failing list rc"
[[ -z "$r" ]] && ck empty empty "failing list read: stdout is empty (no header, no rows)" || ck "$r" empty "failing list stdout"
grep -q 'error: simulated profile list failure' "$TMP/e.list" \
  && ck ok ok "failing list read: nix's stderr reaches the user" || ck "$(cat "$TMP/e.list")" "stderr" "list stderr"
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_TEST_PLIST_FAIL=1 run "$V2P" apps 2>"$TMP/e.apps")"; rc=$?
[[ $rc -ne 0 ]] && ck nonzero nonzero "failing apps read: rc != 0 (got $rc)" || ck "$rc" nonzero "failing apps rc"
[[ -z "$r" ]] && ck empty empty "failing apps read: stdout is empty (no header, no warn)" || ck "$r" empty "failing apps stdout"
grep -q 'error: simulated profile list failure' "$TMP/e.apps" \
  && ck ok ok "failing apps read: nix's stderr reaches the user" || ck "$(cat "$TMP/e.apps")" "stderr" "apps stderr"

step "issue #18: v1 list/apps golden (byte-identical)"
VP1="$TMP/v1prof"; mkdir -p "$VP1" "$TMP/v1store/pkgs-user-environment"
ln -s "$TMP/v1store/pkgs-user-environment" "$VP1/profile"
mkdir -p "$TMP/v1apps/store/share/applications"
: > "$TMP/v1apps/store/share/applications/geany.desktop"
cat > "$TMP/shim/nix-env" <<EOF
#!/bin/bash
echo "nix-env \$*" >> "$TMP/log"
if [[ "\${1:-}" == "-q" && "\${2:-}" == "--out-path" ]]; then
  echo "v1pkg-1.0 $TMP/v1apps/store"
else
  printf 'hello-2.12.1\nneovim-0.10.0\n'
fi
exit 0
EOF
chmod +x "$TMP/shim/nix-env"
r="$(NIXPM_PROFILE_DIR="$VP1" run "$V2P" list 2>&1)"; rc=$?
ck "$rc" 0 "v1 list golden rc=0"
ck "$r" "$(printf '%s\n' '==> Installed Nix packages:' 'hello-2.12.1' 'neovim-0.10.0')" "v1 list output is byte-identical (header before the nix-env call)"
r="$(NIXPM_PROFILE_DIR="$VP1" run "$V2P" apps 2>&1)"; rc=$?
ck "$rc" 0 "v1 apps golden rc=0"
ck "$r" "$(printf '%s\n' '==> Installed packages with .desktop files:' 'v1pkg-1.0' '  geany.desktop')" "v1 apps output is byte-identical"

: > "$TMP/log"
r="$( cd "$TMP" && NIXPM_PROFILE_DIR="$VP1" NIXPM_TEST_CHANNEL_FAIL=1 run "$V2P" update 2>&1)"; rc=$?
ck "$rc" 1 "v1 update exits nonzero when the channel refresh fails (no silent 0)"
printf '%s' "$r" | grep -q 'nix-channel --update failed' && ck ok ok "v1 update names the failed channel refresh" || ck "$r" "msg" "v1 update failure message"

step "issue #38: update refuses positional arguments (D1)"
LIT38="==> Usage: nixpm update — refreshes the package index; it takes no package names. To upgrade one package: 'nixpm upgrade filelight'."
LIT38F="==> Usage: nixpm update — refreshes the package index; it takes no package names. To upgrade one package: 'nixpm upgrade <pkg>'."
LIT38A="==> Usage: nixpm update — refreshes the package index; it takes no package names. To upgrade one package: 'nixpm upgrade a'."

# rows 1-3: v2, named package (rc / stdout+literal / zero calls)
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update filelight </dev/null 2>"$TMP/e38")"; rc=$?
ck "$rc" 1 "v2 update <pkg>: rc=1"
[[ -z "$r" ]] && ck empty empty "v2 refusal: stdout is empty" || ck "$r" empty "v2 refusal stdout"
grep -qxF "$LIT38" "$TMP/e38" && ck ok ok "v2 refusal: exact literal on stderr" || ck "$(cat "$TMP/e38")" "$LIT38" "v2 refusal literal"
[[ ! -s "$TMP/log" ]] && ck ok ok "v2 refusal: ZERO nix calls" || ck "$(cat "$TMP/log")" empty "v2 refusal log"

# rows 4-6: v1, named package (rc / stdout+literal / no nix-channel)
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$VP1" run "$V2P" update filelight </dev/null 2>"$TMP/e38")"; rc=$?
ck "$rc" 1 "v1 update <pkg>: rc=1"
[[ -z "$r" ]] && ck empty empty "v1 refusal: stdout is empty" || ck "$r" empty "v1 refusal stdout"
grep -qxF "$LIT38" "$TMP/e38" && ck ok ok "v1 refusal: exact literal on stderr" || ck "$(cat "$TMP/e38")" "$LIT38" "v1 refusal literal"
grep -q 'nix-channel --update' "$TMP/log" && ck called ok "v1 refusal: no nix-channel --update" || ck ok ok "v1 refusal ran no refresh"

# row 7: bad ref + positional (precedence)
r="$(NIXPM_PROFILE_DIR="$VP" NIXPM_NIXPKGS=nixos-24.05 run "$V2P" update filelight </dev/null 2>&1)"; rc=$?
ck "$rc" 1 "bad ref + <pkg>: rc=1"
printf '%s\n' "$r" | grep -qxF "$LIT38" && ck ok ok "bad ref + <pkg>: exact argument-refusal literal (precedence)" || ck "$r" "$LIT38" "precedence literal"

# row 8: empty string positional
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update "" </dev/null 2>&1)"; rc=$?
ck "$rc" 1 "update '': rc=1"
printf '%s\n' "$r" | grep -qxF "$LIT38F" && ck ok ok "update '': <pkg> fallback literal" || ck "$r" "$LIT38F" "empty-arg literal"

# row 9: bare -- (flag-shaped positional)
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update -- </dev/null 2>&1)"; rc=$?
ck "$rc" 1 "update --: rc=1"
printf '%s\n' "$r" | grep -qxF "$LIT38F" && ck ok ok "update --: <pkg> fallback literal" || ck "$r" "$LIT38F" "dashdash literal"

# row 10: two positionals ($1, not $*)
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update a b </dev/null 2>&1)"; rc=$?
ck "$rc" 1 "update a b: rc=1"
printf '%s\n' "$r" | grep -qxF "$LIT38A" && ck ok ok "update a b: names only the first positional" || ck "$r" "$LIT38A" "two-arg literal"

# rows 11-14: controls, bare update (stdin closed: the preview prompt is TTY-gated)
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update </dev/null 2>&1)"; rc=$?
ck "$rc" 0 "bare v2 update: rc=0"
r="$(NIXPM_PROFILE_DIR="$VP1" run "$V2P" update </dev/null 2>&1)"; rc=$?
ck "$rc" 0 "bare v1 update: rc=0"
r="$(NIXPM_PROFILE_DIR="$VP" run "$V2P" update --no-restart </dev/null 2>&1)"; rc=$?
ck "$rc" 0 "v2 update --no-restart: rc=0 (flag stripped)"
r="$(NIXPM_PROFILE_DIR="$VP1" run "$V2P" update --no-restart </dev/null 2>&1)"; rc=$?
ck "$rc" 0 "v1 update --no-restart: rc=0 (flag stripped)"

step "issue #39: no-arg verbs refuse stray positionals (R1)"
LIT39_LIST="==> Usage: nixpm list — shows installed packages; it takes no arguments."
LIT39_LD="==> Usage: nixpm list-derivations — shows profile derivations; it takes no arguments."
LIT39_APPS="==> Usage: nixpm apps — shows installed apps with launchers; it takes no arguments."
LIT39_MENU="==> Usage: nixpm restart-menu — reloads the desktop menu; it takes no arguments."
LIT39_GENS="==> Usage: nixpm generations — lists profile generations; it takes no arguments."
LIT39_VER="==> Usage: nixpm version — prints the nixpm version; it takes no arguments."

# Every no-arg verb and alias WITH a stray positional: rc 1, the literal
# usage line on stderr, nothing on stdout, and ZERO nix calls. Bare
# --version/-V carry no positional and stay rc 0 (pinned below).
noarg_refuse(){
  local label="$1" lit="$2"; shift 2
  local r rc
  : > "$TMP/log"
  r="$(run "$V2P" "$@" foo 2>"$TMP/e39")"; rc=$?
  ck "$rc" 1 "$label + stray positional: rc=1"
  [[ -z "$r" ]] && ck empty empty "$label refusal: stdout is empty" || ck "$r" empty "$label refusal stdout"
  grep -qxF "$lit" "$TMP/e39" && ck ok ok "$label refusal: exact literal on stderr" || ck "$(cat "$TMP/e39")" "$lit" "$label refusal literal"
  [[ ! -s "$TMP/log" ]] && ck ok ok "$label refusal: ZERO nix calls" || ck "$(cat "$TMP/log")" empty "$label refusal log"
}
noarg_refuse list              "$LIT39_LIST" list
noarg_refuse ls                "$LIT39_LIST" ls
noarg_refuse Q                 "$LIT39_LIST" Q
noarg_refuse list-derivations  "$LIT39_LD"   list-derivations
noarg_refuse ld                "$LIT39_LD"   ld
noarg_refuse apps              "$LIT39_APPS" apps
noarg_refuse restart-menu      "$LIT39_MENU" restart-menu
noarg_refuse refresh           "$LIT39_MENU" refresh
noarg_refuse generations       "$LIT39_GENS" generations
noarg_refuse gens              "$LIT39_GENS" gens
noarg_refuse version           "$LIT39_VER"  version
noarg_refuse --version         "$LIT39_VER"  --version
noarg_refuse -V                "$LIT39_VER"  -V

# version spellings with a stray positional print the usage, not the version.
for v in version --version -V; do
  r="$(run "$V2P" "$v" foo 2>&1)"; rc=$?
  ck "$rc" 1 "$v foo: rc=1"
  printf '%s\n' "$r" | grep -qxF "$LIT39_VER" \
    && ck ok ok "$v foo: prints the usage literal" || ck "$r" "$LIT39_VER" "$v foo usage"
  printf '%s\n' "$r" | grep -q "nixpm $srcver" \
    && ck "$r" "no-version" "$v foo printed the version line" || ck ok ok "$v foo: version line not printed"
done

# bare -V control (bare --version is pinned in the preflight step above).
r="$(run "$NONIXPATH" -V 2>&1)"; rc=$?
ck "$rc|$r" "0|nixpm $srcver" "bare -V (no stray positional): rc=0 and prints the version (D7)"

# --no-restart is stripped before the guard; the positional after it still refuses.
r="$(run "$V2P" list --no-restart 2>&1)"; rc=$?
ck "$rc" 0 "list --no-restart: rc=0 (flag stripped before the guard)"
: > "$TMP/log"
r="$(run "$V2P" list --no-restart foo 2>"$TMP/e39")"; rc=$?
ck "$rc" 1 "list --no-restart foo: rc=1"
grep -qxF "$LIT39_LIST" "$TMP/e39" && ck ok ok "list --no-restart foo: exact literal" || ck "$(cat "$TMP/e39")" "$LIT39_LIST" "no-restart refusal literal"
[[ ! -s "$TMP/log" ]] && ck ok ok "list --no-restart foo: ZERO nix calls" || ck "$(cat "$TMP/log")" empty "no-restart refusal log"

# canonical version --no-restart passes: stripping precedes the guard (D7).
r="$(run "$V2P" version --no-restart 2>&1)"; rc=$?
ck "$rc|$r" "0|nixpm $srcver" "version --no-restart: rc=0 and prints the version (D7)"

# D7: leading -V/--version with ANY extra token refuses, --no-restart included.
for v in --version -V; do
  : > "$TMP/log"
  r="$(run "$V2P" "$v" --no-restart 2>"$TMP/e39")"; rc=$?
  ck "$rc" 1 "$v --no-restart: rc=1 (literal \$# > 1 rule)"
  [[ -z "$r" ]] && ck empty empty "$v --no-restart: stdout is empty" || ck "$r" empty "$v --no-restart stdout"
  grep -qxF "$LIT39_VER" "$TMP/e39" && ck ok ok "$v --no-restart: exact literal on stderr" || ck "$(cat "$TMP/e39")" "$LIT39_VER" "$v --no-restart literal"
  [[ ! -s "$TMP/log" ]] && ck ok ok "$v --no-restart: ZERO nix calls" || ck "$(cat "$TMP/log")" empty "$v --no-restart log"
done

# --no-restart before the version flag: stripped argv is the bare flag, rc 0.
r="$(run "$NONIXPATH" --no-restart --version 2>&1)"; rc=$?
ck "$rc|$r" "0|nixpm $srcver" "--no-restart --version: rc=0 and prints the version"

# empty-string positional still counts (${#args[@]} > 0).
: > "$TMP/log"
r="$(run "$V2P" list '' 2>"$TMP/e39")"; rc=$?
ck "$rc" 1 "list '': rc=1 (empty-string positional counts)"
grep -qxF "$LIT39_LIST" "$TMP/e39" && ck ok ok "list '': exact literal" || ck "$(cat "$TMP/e39")" "$LIT39_LIST" "empty-arg literal"
[[ ! -s "$TMP/log" ]] && ck ok ok "list '': ZERO nix calls" || ck "$(cat "$TMP/log")" empty "empty-arg log"

# help stays unguarded (D2).
r="$(run "$V2P" help foo 2>&1)"; rc=$?
ck "$rc" 0 "help foo: rc=0 (control, D2)"

# Guard beats the nix preflight: no nix on PATH still reports the usage.
r="$(run "$NONIXPATH" list hello 2>&1)"; rc=$?
ck "$rc" 1 "list hello with no nix on PATH: rc=1"
printf '%s\n' "$r" | grep -qxF "$LIT39_LIST" \
  && ck ok ok "no-nix list hello: exact usage literal" || ck "$r" "$LIT39_LIST" "no-nix usage"
printf '%s' "$r" | grep -q 'not installed' \
  && ck "$r" "nix-error" "no-nix list hello reported Nix is not installed" || ck ok ok "no-nix list hello: usage, not 'Nix is not installed'"

# Same with no profile link present, and the shim log stays empty.
mkdir -p "$TMP/noprof39"
: > "$TMP/log"
r="$(NIXPM_PROFILE_DIR="$TMP/noprof39" run "$V2P" list hello 2>&1)"; rc=$?
ck "$rc" 1 "list hello with no profile link: rc=1"
printf '%s\n' "$r" | grep -qxF "$LIT39_LIST" \
  && ck ok ok "no-profile list hello: exact usage literal" || ck "$r" "$LIT39_LIST" "no-profile usage"
[[ ! -s "$TMP/log" ]] && ck ok ok "no-profile list hello: ZERO nix calls" || ck "$(cat "$TMP/log")" empty "no-profile log"

# Verbs that take arguments still reach their own paths.
r="$(run "$V2P" prune 3 </dev/null 2>&1)"; rc=$?
ck "$rc" 1 "prune 3: rc=1 from prune's own empty-profile path"
printf '%s' "$r" | grep -q 'No user-environment generations found' \
  && ck ok ok "prune 3 still reaches cmd_prune" || ck "$r" "prune-path" "prune control"
printf '%s' "$r" | grep -q 'takes no arguments' \
  && ck "$r" "guard-hit" "prune 3 was refused by the no-arg guard" || ck ok ok "prune 3: guard did not intercept"
: > "$TMP/log"
r="$(run "$V2P" search --rebuild q </dev/null 2>&1)"; rc=$?
ck "$rc" 1 "search --rebuild q: rc=1 from the normal no-match path"
printf '%s' "$r" | grep -q "Searching nixpkgs for 'q'" \
  && ck ok ok "search --rebuild q reaches cmd_search" || ck "$r" "search-path" "search control"
printf '%s' "$r" | grep -q "No packages in 'nixpkgs' match 'q'" \
  && ck ok ok "search --rebuild q: normal no-match message" || ck "$r" "no-match" "search no-match"
grep -q 'search' "$TMP/log" \
  && ck ok ok "search --rebuild q made a nix search call (normal path)" || ck "$(cat "$TMP/log")" "search-call" "search control log"

cat > "$TMP/shim/nix-env" <<EOF
#!/bin/bash
exit 3
EOF
chmod +x "$TMP/shim/nix-env"
r="$(NIXPM_PROFILE_DIR="$VP1" run "$V2P" list 2>&1)"; rc=$?
ck "$rc" 3 "v1 list passes nix-env's rc through (3)"
ck "$r" '==> Installed Nix packages:' "v1 header prints BEFORE the nix-env call (failure-path byte identity)"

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

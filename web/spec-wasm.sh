#!/bin/bash
# Embrace's domain specs, compiled for the web flavour and run under Node's WASI: the domain behaves in the browser as
# on the desktop. The same toolchain as web/build.sh (lib/crymble-ui/bin/crymble-web setup). Run from the repository
# root, in the native specs' environment (setup.sh). No CI job runs it: it is run by hand before the page is published
# (README, "In a browser").
#   web/spec-wasm.sh            built at -O0, as a crymble-web build without --release (quick to compile)
#   web/spec-wasm.sh --release  Crystal's --release (LLVM-optimized, flag?(:release) set), as the page is; prints how
#                               many mismatched calls the compiler stubbed (crymble-ui docs/WEB.md, "Optimizing")
# Every build is optimized with wasm-opt as the page's is; the group's run time is printed. KEEP=1 keeps the builds.
#   the group  every spec of the non-GUI group (CI's spec/*.cr spec/table/*.cr) that compiles embrace's source: a
#              path under src/ among its requires (`crystal tool dependencies`, the build's own compiler). One that
#              compiles none of src/ tests nothing of embrace in the browser: it is about the repository (it reads
#              its files, which the WASI sandbox does not hold) and stays native; the run lists them. One that
#              compiles src/ and reads the repository fails here, loudly, as does a group spec that needs a library
#              the toolchain lacks (the link): the domain would not run in the page either.
#   the count  the group's examples natively (`crystal spec --dry-run`): the run must report exactly as many, no
#              failure, no error, and no pending but those for the instruction counters (WASI has no perf_event):
#              each `pending!` prints its reason (web/pending_reasons.cr), and a pending without one fails.
#   control    a planted failure built the same way must be reported as one failure, or this script fails.
# A node that dies on a signal fails the script, naming where its core went (crymble-ui's tools/wasm/run_wasm.sh).
set -euo pipefail

CUI=lib/crymble-ui
HOME_DIR=${CRYMBLE_WASM_HOME:-$HOME/.cache/crymble-wasm}
SDK=$HOME_DIR/wasi-sdk
WORK=$(mktemp -d)
trap '[ -n "${KEEP:-}" ] && echo "spec-wasm.sh: kept $WORK" || rm -rf "$WORK"' EXIT
fail() { echo "spec-wasm.sh: FAIL - $*" >&2; exit 1; }
level=()
case "${1:-}" in
  --release) level=(--release) ;;
  "") ;;
  *) fail "unknown argument $1 (--release, or nothing)" ;;
esac
[ -x "$HOME_DIR/crystal/.build/crystal" ] || fail "no toolchain - run $CUI/bin/crymble-web setup"
# (an older crymble-ui has neither, and its setup.sh, without --check, would rebuild the toolchain instead)
[ -f "$CUI/tools/wasm/run_wasm.sh" ] || fail "needs a crymble-ui with tools/wasm/run_wasm.sh (its main after 1.11.0)"
"$CUI/tools/wasm/setup.sh" --check
source "$CUI/tools/wasm/run_wasm.sh"
# The patched compiler, in the environment crymble-web builds in
crystal_wasm() {
  env -u CRYSTAL_LIBRARY_PATH -u LIBXML_VERSION PATH="$CUI/tools/wasm/shims:$PATH" \
    CRYSTAL_PATH="lib:$HOME_DIR/crystal/src" "$HOME_DIR/crystal/.build/crystal" "$@"
}

# build NAME SPEC-FILE...: one command program running these specs -> $WORK/NAME.out.wasm
build() {
  local name=$1
  shift
  # The collector stays off, as in the page during a tick: wasm keeps locals where Boehm cannot see them, so a
  # collection mid-call frees live objects (crymble-ui's src/web/entry.cr). The group fits in memory without one.
  {
    echo "GC.disable"
    for f in web/pending_reasons.cr "$@"; do echo "require \"./$(realpath --relative-to="$WORK" "$f")\""; done # (Crystal requires relative paths)
  } > "$WORK/$name.cr"
  local line
  line=$(CRYMBLE_WASM_STUB_REPORT=1 crystal_wasm build --cross-compile --target wasm32-unknown-wasi -Dwithout_mt \
    ${level[@]+"${level[@]}"} "$WORK/$name.cr" -o "$WORK/$name" 2> "$WORK/$name.stderr") ||
    { cat "$WORK/$name.stderr" >&2; fail "$name: the compile failed"; }
  grep '^wasm32 stubs:' "$WORK/$name.stderr" | sed "s/^/$name: /" || true
  # shellcheck disable=SC2046
  "$SDK/bin/wasm-ld" "$WORK/$name.wasm" "$HOME_DIR/lib/cpp_tag.o" -o "$WORK/$name.linked.wasm" -L"$HOME_DIR/lib" \
    -L"$SDK/share/wasi-sysroot/lib/wasm32-wasi" $(echo "$line" | tr ' ' '\n' | grep -x -- '-l.*' | grep -vx -- '-lc' | sort -u) \
    -lc -lwasi-emulated-process-clocks -lwasi-emulated-mman -lwasi-emulated-signal \
    -z stack-size=8388608 --stack-first --fatal-warnings || fail "$name: the link failed"
  "$HOME_DIR/binaryen/bin/wasm-opt" -O2 --strip-debug --all-features "$WORK/$name.linked.wasm" -o "$WORK/$name.out.wasm" ||
    fail "$name: wasm-opt failed (an invalid module?)"
}

# The group, derived: each spec's requires, read with the target's flags as far as the tool takes them (added to the
# host's; no require of embrace's names a flag, `--release` included), four at a time
specs=(spec/*_spec.cr spec/table/*_spec.cr)
mkdir "$WORK/deps"
deps() { crystal_wasm tool dependencies -f flat -Dwasm32 -Dwasi -Dwithout_mt "$1" > "$WORK/deps/${1//\//_}"; }
running=0
for f in "${specs[@]}"; do
  deps "$f" &
  if (( ++running == 4 )); then
    wait -n || fail "crystal tool dependencies failed"
    running=$((running - 1))
  fi
done
while (( running-- > 0 )); do wait -n || fail "crystal tool dependencies failed"; done
group=()
native=()
for f in "${specs[@]}"; do
  if grep -q '^src/' "$WORK/deps/${f//\//_}"; then group+=("$f"); else native+=("$f"); fi
done
[ ${#group[@]} -gt 0 ] || fail "no spec compiles src/ - the instrument found nothing"
echo "group: ${#group[@]} specs; native, compiling none of src/: ${native[*]:-none}"

# The count, natively
counted=$(crystal spec "${group[@]}" --dry-run 2>&1) || { echo "$counted" | tail -20 >&2; fail "the native dry run failed"; }
# (a dry run reports every example a success, a declared pending one too)
examples=$(echo "$counted" | sed -n 's/^\([0-9]*\) examples, 0 failures, 0 errors, 0 pending$/\1/p')
[ -n "${examples:-}" ] || { echo "$counted" | tail -5 >&2; fail "the native dry run printed no clean summary"; }

build group "${group[@]}"
rc=0
start=$(date +%s%N)
run_wasm group "$WORK/group.log" command "$WORK/group.out.wasm" || rc=$?
echo "group: ran in $(( ($(date +%s%N) - start) / 1000000 )) ms"
out=$(< "$WORK/group.log")
echo "$out" | grep -E 'examples, |^\s+[0-9]+\) |^pending reason: ' || echo "$out" | grep -v '^    at ' | tail -8
pending=$(echo "$out" | sed -n "s/^$examples examples, 0 failures, 0 errors, \([0-9]*\) pending$/\1/p")
[ "$rc" = 0 ] && [ -n "$pending" ] || fail "expected $examples examples (the native count), 0 failures, 0 errors"
reasons=$(echo "$out" | grep '^pending reason: ' || true)
[ "$(printf '%s' "$reasons" | grep -c '')" = "$pending" ] || fail "$pending pending, not each with its reason listed"
! printf '%s' "$reasons" | grep -v '^pending reason: no perf_event here ' ||
  fail "a pending for another reason than the instruction counters (above)"

cat > "$WORK/planted_spec.cr" <<'EOF'
require "spec"
describe "the control" do
  it "fails on purpose" { (1 + 1).should eq 3 }
end
EOF
build control "$WORK/planted_spec.cr"
run_wasm control "$WORK/control.log" command "$WORK/control.out.wasm" && fail "the planted failure exited 0"
grep -qx "1 examples, 1 failures, 0 errors, 0 pending" "$WORK/control.log" || fail "the planted failure was not reported"
echo "spec-wasm.sh: PASS ($examples examples in the web flavour, $pending pending for the instruction counters; the planted failure reported)"

#!/bin/bash
# full_game_test.sh: the whole verification story in one run — vendor at
# the X86RECOMP pin (fork liberty carries the combined pin), lifter build,
# lift of the real GTAIV.exe (validates tools/x86n.py against the game),
# full game build, ctest with the game's own shaders (GTAIV_GAME_DIR set,
# so the nine *_game halves run instead of skipping), the Python tool
# tests, and a short live smoke run of the game binary.
#   tools/full_game_test.sh [GAME_DIR] [--smoke SECONDS] [--skip-lift]
# GAME_DIR defaults to $GTAIV_GAME_DIR, tools/local.env, then
# ~/GTAIV-1.0.8.0/GTAIV. --smoke 0 skips the live run. Takes a while
# (lift + full build); reruns are incremental.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\n\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

smoke=20 skip_lift=0 arg_game=
for a in "$@"; do
  case "$a" in
    --smoke) die "--smoke needs a value: --smoke=SECONDS" ;;
    --smoke=*) smoke=${a#--smoke=} ;;
    --skip-lift) skip_lift=1 ;;
    *) [ -z "$arg_game" ] || die "unexpected argument: $a"; arg_game=$a ;;
  esac
done

[ -f tools/local.env ] && . tools/local.env
GAME_DIR=${arg_game:-${GTAIV_GAME_DIR:-}}
[ -n "$GAME_DIR" ] || { [ -f "$HOME/GTAIV-1.0.8.0/GTAIV/GTAIV.exe" ] && GAME_DIR="$HOME/GTAIV-1.0.8.0/GTAIV"; }
[ -n "$GAME_DIR" ] && [ -f "$GAME_DIR/GTAIV.exe" ] || die "give the game folder: tools/full_game_test.sh \"/path/to/Grand Theft Auto IV\""
GAME_DIR=$(cd "$GAME_DIR" && pwd)
want=3d90e7c516fa450ca002e5031e62c0f66b404590f33e6cc9793b0da4fffbfd0f
have=$(shasum -a 256 "$GAME_DIR/GTAIV.exe" | cut -d' ' -f1)
[ "$have" = "$want" ] || die "this GTAIV.exe is not 1.0.8.0 as Rockstar signed it (SHA-256 $have)"
export GTAIV_GAME_DIR=$GAME_DIR
say "game: $GAME_DIR"

say "x86recomp vendor at the X86RECOMP pin (fork liberty)"
pin=$(cut -d' ' -f2 X86RECOMP)
[ -n "$pin" ] || die "unreadable X86RECOMP"
if [ ! -d vendor/x86recomp/.git ]; then
  git clone --branch liberty https://github.com/Steelnight/x86recomp vendor/x86recomp
fi
git -C vendor/x86recomp fetch --quiet origin liberty
git -C vendor/x86recomp checkout --quiet "$pin" \
  || die "pin $pin not reachable from fork liberty (Steelnight/x86recomp)"

# The presets name llvm@22; use an installed llvm@23/@22/plain llvm if present.
llvm_args=()
for v in llvm@23 llvm@22 llvm; do
  p=$(brew --prefix "$v" 2>/dev/null || true)
  if [ -n "$p" ] && [ -d "$p/lib" ]; then
    llvm_args=(-DRECOMP_LLVM_ROOT="$p" -DRECOMP_LLVM_DEMANGLE="$p/lib/libLLVMDemangle.a")
    [ -x "$p/bin/llvm-objdump" ] && export OBJDUMP="$p/bin/llvm-objdump"
    say "llvm: $p"
    break
  fi
done

# Measure the vendor's fast-trace static BLAS in every run below (ctest +
# smoke): on by default for the test run only (the vendor default stays
# off); an explicit RECOMP_RT_BLAS_FAST_TRACE=0 in the environment gives
# a baseline run. Needs macOS 26+ (vendor rt_scene.mm); on older macOS
# the vendor warns and falls back to the default BLAS usage, so this
# does not fail the script.
: "${RECOMP_RT_BLAS_FAST_TRACE:=1}"
export RECOMP_RT_BLAS_FAST_TRACE

say "configure + build lifter"
cmake --preset release -DGTAIV_TESTS=ON "${llvm_args[@]}"
cmake --build --preset release --target recomp_lift

if [ "$skip_lift" = 0 ]; then
  # A failed x86n.py run leaves zero-byte .inc files that poison the next
  # build (native.cpp includes them); clear empties so the lift rewrites all.
  find generated/native -size 0 -delete 2>/dev/null || true
  say "lift the real GTAIV.exe (tools/lift.sh)"
  tools/lift.sh
fi
if [ "$skip_lift" = 0 ] && find generated/native -name '*.inc' -size 0 | grep -q .; then
  die "lift left empty .inc files (x86n.py refusals?): $(find generated/native -size 0 | head -3)"
fi

say "build the game + tests"
cmake --build --preset release
[ -x out/build/release/gtaiv ] || die "no out/build/release/gtaiv after build"

say "ctest with GTAIV_GAME_DIR (real-shader halves must run, not skip)"
ctest_log=$(mktemp "${TMPDIR:-/tmp}/full_game_test_ctest.XXXXXX.log")
if ! ctest --test-dir out/build/release --output-on-failure 2>&1 | tee "$ctest_log"; then
  die "ctest failed (log: $ctest_log)"
fi
if grep -A 30 "following tests SKIPPED" "$ctest_log" | grep -q "_game"; then
  die "shader *_game tests SKIPPED despite GTAIV_GAME_DIR (log: $ctest_log)"
fi

say "Python tool tests"
python3 -m unittest discover -s tests

if [ "$smoke" != 0 ]; then
  say "smoke run: gtaiv for ${smoke}s"
  smoke_log=$(mktemp "${TMPDIR:-/tmp}/full_game_test_smoke.XXXXXX.log")
  out/build/release/gtaiv --game-dir "$GAME_DIR" >"$smoke_log" 2>&1 &
  pid=$!
  sleep "$smoke"
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    say "smoke run stayed up ${smoke}s (log tail:)"
    tail -n 5 "$smoke_log"
  else
    wait "$pid" && rc=0 || rc=$?
    die "game exited early (rc=$rc) during smoke run; log: $smoke_log"
  fi
fi

say "FULL GAME TEST PASS"

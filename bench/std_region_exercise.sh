#!/usr/bin/env bash
# Exercises `std/region`: aligned, zeroed, non-overlapping allocations the
# collector keeps, zeroed by `free` and reused; the write barrier on the
# chunk links; no list naming a chunk as it is freed; and the refusal of a
# wasm32 build.
#
#     bash bench/std_region_exercise.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# The gate runs the compiler the caller names; bin/iyi is a POSIX shell
# wrapper a Windows build cannot run.
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A native compiler cannot resolve this shell's own path mapping.
WINDOWS=""
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    WINDOWS=1
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    PSEP=';'
    ;;
  *) PSEP=':' ;;
esac

# The negative proofs are patched by python, resolved once and proven to run.
PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

status=0
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"

build_and_run() { # build_and_run <label> <name> [build flags]
  local label="$1" name="$2"
  shift 2
  if ! "$IYI" build "$@" -o "$WORK/$name" "$REPO/bench/std_region_exercise.iyi" >"$WORK/$name.build.log" 2>&1; then
    echo "$label: did not build"
    sed -n '1,20p' "$WORK/$name.build.log"
    status=1
    return
  fi
  if ! "$WORK/$name" >"$WORK/$name.out" 2>&1; then
    echo "$label: run failed"
    status=1
  fi
  if ! grep -q "ALL CHECKS PASSED" "$WORK/$name.out"; then
    echo "$label: missing pass sentinel"
    status=1
  fi
  sed 's/^/  /' "$WORK/$name.out"
}

echo "== the std/region exercise, plain build"
build_and_run plain region-plain

echo
echo "== the same program with optimisation on (--release)"
build_and_run release region-release --release >/dev/null

# Writes a copy of the module into $WORK/<name>/std, each <old> replaced by the
# <new> after it, and builds the exercise against it. A broken copy must
# compile: one that does not also "fails", and proves nothing.
build_patched() { # build_patched <label> <name> <old> <new> [<old> <new> ...]
  local label="$1" name="$2"
  shift 2
  mkdir -p "$WORK/$name/std"
  "$PY" - "$REPO/src/std/region.iyi" "$WORK/$name/std/region.iyi" "$@" <<'PATCH' || { status=1; return 1; }
import sys
from pathlib import Path
src = Path(sys.argv[1]).read_text()
pairs = sys.argv[3:]
for old, new in zip(pairs[::2], pairs[1::2]):
    if old not in src:
        raise SystemExit("patch site missing: " + old)
    src = src.replace(old, new, 1)
Path(sys.argv[2]).write_text(src)
PATCH
  if ! IYI_PATH="$WORK/$name${PSEP}$IYI_PATH" "$IYI" build -o "$WORK/$name/program" "$REPO/bench/std_region_exercise.iyi" >"$WORK/$name/build.log" 2>&1; then
    echo "  $label: the patched copy did not compile"
    sed -n '1,20p' "$WORK/$name/build.log"
    status=1
    return 1
  fi
}

prove_fails() { # prove_fails <label> <name> <phrase> <old> <new> [<old> <new> ...]
  local label="$1" name="$2" phrase="$3"
  shift 3
  if [ -z "$PY" ]; then
    echo "  $label: skipped, no working python3"
    return
  fi
  build_patched "$label" "$name" "$@" || return
  if "$WORK/$name/program" >"$WORK/$name/out" 2>&1; then
    echo "  $label: the exercise PASSED on a broken module"
    status=1
  elif ! grep -qF -- "$phrase" "$WORK/$name/out"; then
    echo "  $label: failed, but not at \"$phrase\""
    sed -n '1,20p' "$WORK/$name/out"
    status=1
  else
    echo "  $label: caught at \"$(grep -m1 -F -- "$phrase" "$WORK/$name/out" | sed 's/^.*ASSERTION/ASSERTION/')\""
  fi
}

echo
echo "== proving the checks can fail when the module is broken"
prove_fails "a spare left dirty" broken_dirty "ASSERTION FAILED: free leaves a spare chunk zeroed" \
  'Pointer(UInt64).new(word)[0] = 0_u64' 'Pointer(UInt64).new(word)[0] = Pointer(UInt64).new(word)[0]'
prove_fails "free keeping an oversized chunk" broken_large "ASSERTION FAILED: free gives an oversized chunk back" \
  '      give_back(large)
' ''
prove_fails "free dropping its chunks" broken_drop "ASSERTION FAILED: the same requests land in the same chunks" \
  '      @spare = Pointer(Void).new(chunk)
      chunk = following' '      chunk = following'
prove_fails "a cursor that does not advance" broken_overlap "ASSERTION FAILED: every allocation is zeroed" \
  '@cursor = start + need' '@cursor = start'

# No list may name a chunk once it is freed: a collection can run between two
# frees. The copy asks after each one.
FREE_LARGE='      give_back(large)
'
ASK_LARGE="$FREE_LARGE"'      raise "ASSERTION FAILED: free names no chunk it has freed" unless @large.address == 0_u64
'
FREE_SPARE='      give_back(chunk)
'
ASK_SPARE="$FREE_SPARE"'      raise "ASSERTION FAILED: release names no chunk it has freed" unless @spare.address == 0_u64
'

echo
echo "== no list names a chunk as it is freed"
if [ -z "$PY" ]; then
  echo "  skipped, no working python3"
elif build_patched "asked after every free" asked "$FREE_LARGE" "$ASK_LARGE" "$FREE_SPARE" "$ASK_SPARE"; then
  if "$WORK/asked/program" >"$WORK/asked/out" 2>&1 && grep -q "ALL CHECKS PASSED" "$WORK/asked/out"; then
    echo "  both lists are dropped before their first chunk is freed"
  else
    echo "  a list still named a freed chunk:"
    grep -m1 -F "ASSERTION" "$WORK/asked/out" || sed -n '1,20p' "$WORK/asked/out"
    status=1
  fi
fi
prove_fails "release dropping its list last" held_spare "ASSERTION FAILED: release names no chunk it has freed" \
  '    chunk = @spare.address
    @spare = Pointer(Void).new(0_u64)
' '    chunk = @spare.address
' "$FREE_SPARE" "$ASK_SPARE"
prove_fails "free dropping its oversized list last" held_large "ASSERTION FAILED: free names no chunk it has freed" \
  '    large = @large.address
    @large = Pointer(Void).new(0_u64)
' '    large = @large.address
' "$FREE_LARGE" "$ASK_LARGE"

# A link stored without the write barrier is lost only to a mark running at
# that moment, which no run can be made to meet. The built program is read
# instead: each of Region's four link writers stores through the `Void*`
# setter, and the setter calls the barrier. The module's code is the same on
# every system, so Linux and macOS, whose programs name their functions,
# answer for it.
link_stores() { # link_stores <program>
  objdump -d "$1" | awk '
    /^[0-9a-f]+ <.*>:$/ {
      fn = ""
      setter = index($0, "Pointer(Pointer(Void))^Pointer(T)#[]=<") > 0
      if (index($0, "Std::Region::Region#alloc<")) fn = "alloc"
      if (index($0, "Std::Region::Region#link<")) fn = "link"
      if (index($0, "Std::Region::Region#take_spare<")) fn = "take_spare"
      if (index($0, "Std::Region::Region#free:")) fn = "free"
      next
    }
    fn != "" && index($0, "Pointer(Pointer(Void))^Pointer(T)#[]=<") { count[fn]++ }
    setter && /__iyi_write_barrier>/ { barriered = 1 }
    END { printf "alloc=%d link=%d take_spare=%d free=%d barriered=%d\n", count["alloc"], count["link"], count["take_spare"], count["free"], barriered }
  '
}

echo
echo "== every chunk link is stored through the write barrier"
WANTED="alloc=1 link=1 take_spare=1 free=1 barriered=1"
if [ -n "$WINDOWS" ] || [ -z "$PY" ] || ! command -v objdump >/dev/null 2>&1; then
  echo "  skipped: it needs python3, objdump and a program that names its functions"
else
  found="$(link_stores "$WORK/region-plain")"
  if [ "$found" = "$WANTED" ]; then
    echo "  alloc, link, take_spare and free each link chunks behind the barrier"
  else
    echo "  wanted $WANTED, found $found"
    status=1
  fi
  if build_patched "links stored as integers" raw_links \
    'Pointer(Void*).new(chunk)[0] = @large' 'Pointer(UInt64).new(chunk)[0] = @large.address' \
    'Pointer(Void*).new(chunk)[0] = @head' 'Pointer(UInt64).new(chunk)[0] = @head.address' \
    'Pointer(Void*).new(previous)[0] = following' 'Pointer(UInt64).new(previous)[0] = following.address' \
    'Pointer(Void*).new(chunk)[0] = @spare' 'Pointer(UInt64).new(chunk)[0] = @spare.address'; then
    found="$(link_stores "$WORK/raw_links/program")"
    case "$found" in
      "alloc=0 link=0 take_spare=0 free=0 "*) echo "  links stored as integers: caught ($found)" ;;
      *)
        echo "  links stored as integers: not caught, found $found"
        status=1
        ;;
    esac
  fi
fi

# The wasm32 heap takes no chunk back, so the module refuses the target by name.
echo
echo "== a wasm32 build is refused with a sentence"
printf 'import std/region::{Region}\nRegion.new.alloc(16_u64)\n' >"$WORK/refused.iyi"
# Windows' LLVM carries x86 and AArch64 only, so there the compiler refuses the target before the module is read
# (as in bench/std_weak_ref_exercise.sh).
if [ -n "$WINDOWS" ]; then
  echo "  skipped: this compiler's LLVM has no WebAssembly back end"
elif "$IYI" build --target wasm32-wasi --cross-compile -o "$WORK/refused" "$WORK/refused.iyi" >"$WORK/refused.log" 2>&1; then
  echo "  the module BUILT for wasm32 (it should have refused)"
  status=1
elif grep -q "Error: std/region takes its chunks from iyi's own collector" "$WORK/refused.log"; then
  echo "  refused at compile time: $(grep -m1 'Error: std/region' "$WORK/refused.log" | sed 's/^Error: //')"
else
  echo "  the build failed, but not with the module's sentence:"
  tail -5 "$WORK/refused.log" | sed 's/^/    /'
  status=1
fi

echo
if [ "$status" -eq 0 ]; then
  echo "the std/region exercise holds"
else
  echo "the std/region exercise did not hold"
fi
exit $status

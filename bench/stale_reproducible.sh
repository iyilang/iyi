#!/usr/bin/env bash
# Gate for S2: RG1 (reproducible compiler build), RG7 (deterministic parallel
# codegen) and RG8 (what a build says does not depend on the walk's threads).
#
#     bash bench/stale_reproducible.sh [all|rg1|rg7|rg8]
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) WINDOWS=1; PSEP=';'; REPO="$(cygpath -m "$REPO")" ;;
  *) WINDOWS=0; PSEP=':' ;;
esac

PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

if [ -z "$PY" ]; then
  echo "python3 required for reproducible check" >&2
  exit 1
fi

if [ "$WINDOWS" -eq 1 ]; then
  IYI="${IYI:-$REPO/.build/iyi.exe}"
  IYI="$(cygpath -m "$IYI")"
else
  IYI="${IYI:-$REPO/bin/iyi}"
fi
if [ ! -x "$IYI" ]; then
  if [ "$WINDOWS" -eq 1 ]; then
    echo "iyi compiler not found at $IYI; build .build/iyi.exe first" >&2
    exit 1
  fi
  echo "iyi compiler not found at $IYI. Building..." >&2
  if [ "$(uname -s)" = Darwin ]; then
    export LIBRARY_PATH="${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}"
  fi
  make -C "$REPO" -j8 iyi
fi

MODE="${1:-all}"

export ZERO_AR_DATE=1
export SOURCE_DATE_EPOCH="$(git -C "$REPO" show -s --format=%ct HEAD 2>/dev/null || cat "$REPO/src/SOURCE_DATE_EPOCH" 2>/dev/null || echo 0)"
export IYI_PATH="$REPO/src${PSEP}$REPO/samples/iyi"
export IYI_LIBRARY_PATH="$REPO/lib"
WORK="$(mktemp -d /tmp/stale-repro-work.XXXXXX)"
[ "$WINDOWS" -eq 0 ] || WORK="$(cygpath -m "$WORK")"
CACHE="$WORK/cache"
mkdir -p "$CACHE"
export IYI_CACHE_DIR="$CACHE"

cleanup() {
  rm -rf "$WORK"
}
trap cleanup EXIT

# A build over an image that is still there is not the build of a clean
# directory on Windows: link.exe finds the debug database beside the image
# and counts a rebuild of it (the CodeView entry's age, 1 and then 2), and
# /Brepro derives the PE timestamp and the entry's signature from the bytes,
# so the second build of one program at one -o differed from the first in
# that one byte and the fields hashed from it (cmp -l: 1 byte, job
# 139201230070; 69 bytes in bench/stale_callpath.sh's measurement). Both
# gates here build to one -o twice, so each build starts from no image and no
# database.
fresh_image() {
  rm -f "$1" "${1%.exe}.pdb"
}

run_rg7() {
  echo "== Running RG7: parallel codegen determinism (--threads 1 vs 8) =="
  local mismatches=0
  local total=0

  for prog in "$REPO"/samples/iyi/*.iyi; do
    [ -f "$prog" ] || continue
    name="$(basename "$prog")"
    out="$WORK/prog_out"
    [ "$WINDOWS" -eq 0 ] || out="$out.exe"
    saved="$WORK/prog_t1"

    rm -rf "$CACHE"/*
    fresh_image "$out"
    "$IYI" build --threads 1 -o "$out" "$prog"
    cp "$out" "$saved"

    rm -rf "$CACHE"/*
    fresh_image "$out"
    "$IYI" build --threads 8 -o "$out" "$prog"

    if cmp "$saved" "$out" >/dev/null 2>&1; then
      echo "  RG7 OK: $name"
    else
      echo "  RG7 MISMATCH: $name" >&2
      mismatches=$((mismatches + 1))
    fi
    total=$((total + 1))
  done

  if [ "$mismatches" -gt 0 ]; then
    echo "RG7 FAILED: $mismatches mismatches out of $total" >&2
    return 1
  fi
  echo "RG7 PASSED: all $total C2 programs matched byte-for-byte across --threads 1 and 8"
}

# RG8: the passes after typing read the program on --threads threads
# (`Iyi::WorkPool`) and merge what they read in the serial walk's order, so
# no thread count, no run and no order of the walk may change what a build
# says. `IYI_WALK_ORDER=last` makes a thread take the task found last, so
# one thread meets the defs in another order: a per-thread memo whose
# answer depended on the order it was asked in gave a module one refused
# place instead of six (UnsafeCheck#pointer_in?), which a scheduler shows
# only by chance. Each fixture's output and exit code under --threads 1 is
# the oracle for --threads 2 and 8, both orders, twice each; each sample
# built with the order turned around is the one built without.
rg8_fixtures() {
  local dir="$1"
  mkdir -p "$dir/raw"
  cat > "$dir/raw/cell.iyi" <<'IYI'
@[Unsafe("a cell keeps its value in memory it allocates itself")]
module raw/cell

pub class Cell(T)
  def initialize(value : T)
    @slot = Pointer(T).malloc(1_u64)
    @slot.value = value
  end

  def get : T
    @slot.value
  end
end
IYI
  cat > "$dir/raw/peek.iyi" <<'IYI'
module raw/peek

pub def peek(text : String) : UInt8
  text.to_unsafe.value
end

pub def blank : Int32
  x = uninitialized Int32
  x
end
IYI
  # Two modules refused, each at its first place, with its count.
  cat > "$dir/twomods.iyi" <<'IYI'
module twomods

import raw/peek::{peek, blank}

def own(n : Int32) : Int32
  y = uninitialized Int32
  n
end

puts peek("a")
puts blank
puts own(1)
IYI
  # A type that holds itself: the count the order changed. Read in the
  # walk's own order, the first copy asks `R` first and the turned one
  # `Array(R)`, so a memo that depends on the order fails one of them in
  # either order.
  cat > "$dir/selfheld.iyi" <<'IYI'
alias R = Array(R) | Pointer(Int32)

def take(r : R) : Int32
  1
end

def list(a : Array(R)) : Int32
  a.size
end

r = [] of R
take(r)
list(r)
IYI
  cat > "$dir/selfheld_turned.iyi" <<'IYI'
alias R = Array(R) | Pointer(Int32)

def list(a : Array(R)) : Int32
  a.size
end

def take(r : R) : Int32
  1
end

r = [] of R
list(r)
take(r)
IYI
  # Each spawn's note of the unsafe module its block reaches (SpawnReach).
  cat > "$dir/spawned.iyi" <<'IYI'
module spawned

import raw/cell::{Cell}

group do |g|
  g.spawn { puts Cell(Int32).new(1).get }
  g.spawn { puts Cell(String).new("b").get }
end
IYI
  # The reach proof's refusal, read from its graph walk.
  cat > "$dir/unguarded.iyi" <<'IYI'
module unguarded

class Database
  def initialize
    @total = 0
  end

  def query_one(n : Int64) : Int64
    @total += 1
    n
  end
end

@[SafeReach("one task asks at a time")]
DATABASE = Database.new

def ask(n : Int64) : Int64
  DATABASE.query_one(n)
end

group do |g|
  g.spawn(unit: :new) { ask(1_i64) }
  g.spawn(unit: :new) { ask(2_i64) }
end
IYI
}

run_rg8() {
  echo "== Running RG8: what a build says is the same on any thread count and walk order =="
  local dir="$WORK/rg8"
  local mismatches=0
  local total=0
  rg8_fixtures "$dir"
  local fixture threads order round said rc
  for fixture in twomods selfheld selfheld_turned spawned unguarded; do
    rm -rf "$CACHE"/*
    rc=0
    IYI_PATH="$REPO/src${PSEP}$dir" "$IYI" build --no-codegen --explain-spawn --threads 1 "$dir/$fixture.iyi" > "$dir/$fixture.oracle" 2>&1 || rc=$?
    echo "rc=$rc" >> "$dir/$fixture.oracle"
    for order in first last; do
      for threads in 1 2 8; do
        [ "$order" = first ] && [ "$threads" = 1 ] && continue
        for round in 1 2; do
          said="$dir/$fixture.$order.$threads.$round"
          rm -rf "$CACHE"/*
          rc=0
          IYI_WALK_ORDER="$order" IYI_PATH="$REPO/src${PSEP}$dir" "$IYI" build --no-codegen --explain-spawn --threads "$threads" "$dir/$fixture.iyi" > "$said" 2>&1 || rc=$?
          echo "rc=$rc" >> "$said"
          total=$((total + 1))
          if ! cmp "$dir/$fixture.oracle" "$said" >/dev/null 2>&1; then
            echo "  RG8 MISMATCH: $fixture.iyi, walk order $order, --threads $threads, run $round:" >&2
            diff "$dir/$fixture.oracle" "$said" >&2 || true
            mismatches=$((mismatches + 1))
          fi
        done
      done
    done
    echo "  RG8 OK: $fixture.iyi said $(grep -c . "$dir/$fixture.oracle") lines, $(tail -1 "$dir/$fixture.oracle")"
  done
  # A fixture whose oracle says nothing would prove nothing.
  grep -qF '(1 more place in this module does the same)' "$dir/twomods.oracle" &&
    grep -qF '(5 more places in this module do the same)' "$dir/selfheld.oracle" &&
    grep -qF '(5 more places in this module do the same)' "$dir/selfheld_turned.oracle" &&
    grep -qF 'spawn reaches unsafe code in raw/cell' "$dir/spawned.oracle" &&
    grep -qF '@[SafeReach] on `DATABASE` is refused' "$dir/unguarded.oracle" || {
    echo "RG8 FAILED: a fixture's oracle does not say what the fixture is for:" >&2
    tail -n 4 "$dir"/*.oracle >&2
    return 1
  }

  local prog name out saved
  for prog in "$REPO"/samples/iyi/*.iyi; do
    [ -f "$prog" ] || continue
    name="$(basename "$prog")"
    out="$WORK/prog_out"
    [ "$WINDOWS" -eq 0 ] || out="$out.exe"
    saved="$WORK/prog_first"
    rm -rf "$CACHE"/*
    fresh_image "$out"
    "$IYI" build --threads 1 -o "$out" "$prog"
    cp "$out" "$saved"
    rm -rf "$CACHE"/*
    fresh_image "$out"
    IYI_WALK_ORDER=last "$IYI" build --threads 1 -o "$out" "$prog"
    total=$((total + 1))
    if cmp "$saved" "$out" >/dev/null 2>&1; then
      echo "  RG8 OK: $name, walk order turned around"
    else
      echo "  RG8 MISMATCH: $name, walk order turned around" >&2
      mismatches=$((mismatches + 1))
    fi
  done

  if [ "$mismatches" -gt 0 ]; then
    echo "RG8 FAILED: $mismatches mismatches out of $total" >&2
    return 1
  fi
  echo "RG8 PASSED: all $total builds said what --threads 1 in the walk's own order said"
}

run_rg1() {
  echo "== Running RG1: reproducible compiler build =="
  local rg1_dir="$WORK/rg1"
  mkdir -p "$rg1_dir"

  echo "  copying source tree to $rg1_dir..."
  if command -v rsync >/dev/null 2>&1; then
    rsync -a --exclude='.git' --exclude='.build' "$REPO/" "$rg1_dir/"
  elif [ "$WINDOWS" -eq 1 ]; then
    # Git's tar cannot make the tree's symlinks here (`Cannot create symlink
    # to 'x86_64-windows-msvc'`, exit 2): the lib_c aliases of other targets
    # are not part of a native build, so the copy leaves every symlink out.
    (cd "$REPO" && find . \( -name .git -o -name .build \) -prune -o ! -type l ! -type d -print0 | tar --null -T - -cf -) | (cd "$rg1_dir" && tar -xf -)
  else
    (cd "$REPO" && tar --exclude='.git' --exclude='.build' -cf - .) | (cd "$rg1_dir" && tar -xf -)
  fi

  # Apply any extra build flags for mutation testing if requested
  local extra_flags="${RG1_EXTRA_FLAGS:-}"

  echo "  computing build-input digests..."
  local llvm_cfg
  llvm_cfg="$("$REPO/src/llvm/ext/find-llvm-config.sh" 2>/dev/null || true)"
  local llvm_ver="${LLVM_VERSION:-}"
  if [ -n "$llvm_cfg" ] && command -v "$llvm_cfg" >/dev/null 2>&1; then
    llvm_ver="$("$llvm_cfg" --version 2>/dev/null || true)"
  fi
  local bootstrap_compiler_ver
  bootstrap_compiler_ver="$(bash "$REPO/bench/stale_store_concurrency.sh" --crystal env CRYSTAL_VERSION 2>/dev/null || true)"
  local c1_flags="-D strict_multi_assign -D preview_overload_order -Dwithout_openssl -Dwithout_zlib -Dwithout_iconv -Dgc_none"
  local c2_flags="$c1_flags"
  if [ -n "$extra_flags" ]; then
    c2_flags="$c2_flags $extra_flags"
  fi

  digest1="$("$PY" "$REPO/scripts/build_inputs.py" --root "$REPO" --llvm-version "$llvm_ver" --crystal-version "$bootstrap_compiler_ver" --flags "$c1_flags")"
  digest2="$("$PY" "$rg1_dir/scripts/build_inputs.py" --root "$rg1_dir" --llvm-version "$llvm_ver" --crystal-version "$bootstrap_compiler_ver" --flags "$c2_flags")"

  echo "  compiler 1 build-inputs: $digest1"
  echo "  compiler 2 build-inputs: $digest2"

  if [ "$digest1" != "$digest2" ]; then
    echo "RG1 FAILED: build-input digests differ! $digest1 != $digest2" >&2
    return 1
  fi

  echo "  building second compiler at $rg1_dir..."
  if [ "$(uname -s)" = Darwin ]; then
    export LIBRARY_PATH="${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}"
  fi
  export IYI_CACHE_DIR="$rg1_dir/cache"
  # The commit compiler 1 carries, not HEAD: `make` does not rebuild the
  # compiler for a commit that touches no compiler source, so after one its
  # stamp is older than HEAD, and every program differed by the stamp alone.
  local commit
  commit="$("$IYI" --version 2>/dev/null | sed -n 's/.*\[\([0-9a-f]*\)\].*/\1/p' | head -1)"
  [ -n "$commit" ] || commit="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo "")"
  # The stamp's date too: it is the day of SOURCE_DATE_EPOCH when compiler 1
  # was built, which an incremental rebuild does not renew, so a compiler built
  # yesterday stamps yesterday whatever HEAD's commit time says now.
  local stamp_date stamp_epoch
  stamp_date="$("$IYI" --version 2>/dev/null | sed -n 's/.*(\([0-9][0-9-]*\)).*/\1/p' | head -1)"
  if [ -n "$stamp_date" ]; then
    stamp_epoch="$("$PY" -c 'import sys,datetime; print(int(datetime.datetime.strptime(sys.argv[1], "%Y-%m-%d").replace(tzinfo=datetime.timezone.utc).timestamp()))' "$stamp_date" 2>/dev/null || true)"
    [ -z "$stamp_epoch" ] || SOURCE_DATE_EPOCH="$stamp_epoch"
  fi
  local c2_iyi="$rg1_dir/.build/iyi"
  if [ "$WINDOWS" -eq 1 ]; then
    mkdir -p "$rg1_dir/.build"
    cp "$REPO/.build/crystal.exe" "$REPO/.build/LLVM-C.dll" "$rg1_dir/.build/"
    # Without the two search paths this script exports for the programs it
    # builds: the fork's compiler reads IYI_LIBRARY_PATH as THE place to find
    # libraries, so with it set to the repository's lib the build of the
    # compiler itself stopped at "Cannot locate the .lib files for the
    # following libraries: llvm" (llvm-dynamic.lib is in CRYSTAL_LIBRARY_PATH;
    # job 139233358204 failed with them, and the same make without them
    # passed in that job's probe step).
    env -u IYI_LIBRARY_PATH -u IYI_PATH make -C "$rg1_dir" -f Makefile.win iyi FLAGS="$extra_flags" IYI_CONFIG_BUILD_COMMIT="$commit" SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH"
    c2_iyi="$c2_iyi.exe"
  else
    make -C "$rg1_dir" -j8 iyi FLAGS="$extra_flags" IYI_CONFIG_BUILD_COMMIT="$commit" SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH"
  fi
  if [ ! -x "$c2_iyi" ]; then
    echo "RG1 FAILED: second compiler binary not found at $c2_iyi" >&2
    return 1
  fi

  echo "  comparing C2 program outputs between compiler 1 and compiler 2..."
  local mismatches=0
  local total=0

  for prog in "$REPO"/samples/iyi/*.iyi; do
    [ -f "$prog" ] || continue
    name="$(basename "$prog")"
    out="$WORK/prog_out"
    [ "$WINDOWS" -eq 0 ] || out="$out.exe"
    saved="$WORK/prog_c1"

    rm -rf "$CACHE"/*
    fresh_image "$out"
    "$IYI" build -o "$out" "$prog"
    cp "$out" "$saved"

    rm -rf "$CACHE"/*
    fresh_image "$out"
    "$c2_iyi" build -o "$out" "$prog"

    if cmp "$saved" "$out" >/dev/null 2>&1; then
      echo "  RG1 OK: $name"
    else
      echo "  RG1 MISMATCH: $name" >&2
      mismatches=$((mismatches + 1))
    fi
    total=$((total + 1))
  done

  # Clean up second compiler immediately to save disk
  rm -rf "$rg1_dir"

  if [ "$mismatches" -gt 0 ]; then
    echo "RG1 FAILED: $mismatches mismatches out of $total" >&2
    return 1
  fi
  echo "RG1 PASSED: all $total C2 programs matched byte-for-byte across both compilers"
}

case "$MODE" in
  rg1)
    run_rg1
    ;;
  rg7)
    run_rg7
    ;;
  rg8)
    run_rg8
    ;;
  all)
    run_rg7
    run_rg8
    run_rg1
    ;;
  *)
    echo "Usage: $0 [all|rg1|rg7|rg8]" >&2
    exit 1
    ;;
esac

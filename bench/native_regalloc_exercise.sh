#!/usr/bin/env bash
# The register allocation gate (SPEC 2.2 step 4, SPEC 3.5; slice C3c).
# Every host emits the native_cg and native_regalloc fixtures under pin and
# linear, compares repeated linear objects, and reports per-fixture spills.
# macOS arm64 additionally links and runs both allocators against hosted twins,
# checks the libSystem floor and signatures, and exercises runtime mutations.
# Both collector-constraint refusal mutations run on every host.
#
#   bench/native_regalloc_exercise.sh
#
# The selfhost Linux x86_64, macOS arm64 and Windows x86_64 jobs run this gate.
set -u
cd "$(dirname "$0")/.." || exit 1
. bench/lib/host.sh || exit 1
require_test_host || exit 1
unset IYI_NATIVE_LIVENESS
if [ -z "$PY" ]; then
  echo "a functional Python interpreter is required" >&2
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
head=$(git rev-parse HEAD) || exit 1
printf 'checked-out HEAD: %s\nPython: %s\n' "$head" "$(command -v "$PY")"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-regalloc.XXXXXX") || exit 1
RESTORE_FILE=""
RESTORE_BACKUP=""
restore_source() {
  if [ -n "$RESTORE_FILE" ]; then
    if ! cp "$RESTORE_BACKUP" "$RESTORE_FILE"; then
      echo "FAIL: could not restore $RESTORE_FILE; backup kept at $RESTORE_BACKUP" >&2
      return 1
    fi
    RESTORE_FILE=""
    RESTORE_BACKUP=""
  fi
}
cleanup() {
  restore_source || return 1
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/native_signature.sh
. bench/lib/bounded_run.sh
export NATIVE_SIGNATURE_FAILURE_FILE="$WORK/signature-failure"

FIX_CG=bench/fixtures/native_cg
FIX_RA=bench/fixtures/native_regalloc
DRV="$WORK/native_cg$EXE"
build_driver() {
  ./bin/iyi build -o "$(native_path "$1")" "$(native_path src/compiler/tools/native_cg.iyi)" \
    >"$WORK/build.$(basename "$1").log" 2>&1
}

echo "== 1. build the driver with the hosted compiler"
if ! build_driver "$DRV"; then
  cat "$WORK/build.$(basename "$DRV").log"
  fail "the driver does not build"
  echo "== SOME REGISTER ALLOCATION CHECKS FAILED"
  exit 1
fi
printf 'driver: %s\n' "$(native_path "$DRV")"
if [ "$HOST_OS" = darwin ]; then
  file "$DRV" || fail "could not identify the driver executable"
fi

echo "== 2. the driver links only libSystem on Darwin"
if [ "$HOST_OS" = darwin ]; then
  if libs=$(otool -L "$DRV"); then
    libs=$(printf '%s\n' "$libs" | sed -n '2,$p' | sed 's/^[[:space:]]*//; s/ (.*//')
    bad=$(printf '%s\n' "$libs" | grep -v '^/usr/lib/libSystem.B.dylib$' | grep -v '^$' || true)
    if [ -z "$libs" ] || [ -n "$bad" ]; then
      printf '%s\n' "$libs"
      fail "the driver's Darwin dependencies are not limited to libSystem"
    else
      echo "links: $(printf '%s' "$libs" | tr '\n' ' ')"
    fi
  else
    fail "could not inspect the driver's Darwin dependencies"
  fi
else
  host_limited "the libSystem floor is a Darwin property; the codegen gate inspects this driver's native platform floor"
fi

# A nonzero driver exit is a refusal (1); missing input or output is invalid (2).
emit_obj() {
  local drv=$1 alloc=$2 ir=$3 obj=$4 log=$5 native_ir native_obj
  [ -f "$ir" ] && [ -x "$drv" ] || return 2
  native_ir=$(native_path "$ir") || return 2
  native_obj=$(native_path "$obj") || return 2
  rm -f "$obj" || return 2
  if IYI_NATIVE_REGALLOC=$alloc "$drv" obj "$native_ir" "$native_obj" >"$log" 2>&1; then
    :
  else
    case $? in
      126|127) echo "driver could not be executed" >>"$log"; return 2 ;;
      *) return 1 ;;
    esac
  fi
  if [ ! -s "$obj" ]; then
    echo "driver succeeded without producing a nonempty object: $obj" >>"$log"
    return 2
  fi
}

fixture_key() {
  printf '%s.%s\n' "$(basename "$(dirname "$1")")" "$(basename "$1" .ir)"
}

# Link and run an emitted object on macOS arm64. Link and signature errors
# have distinct statuses so they cannot be credited as mutation detections.
run_obj() {
  local obj=$1 prefix=$2 result
  [ -s "$obj" ] || return 2
  cc "$obj" bench/fixtures/native_cg/rt_stub.c -o "$prefix.bin" >"$prefix.link.log" 2>&1 || return 3
  native_signature_ok "$prefix.bin" || return 4
  bounded_run 20 "$prefix.bin" "$prefix"
  result=$?
  case "$result" in
    0) return 0 ;;
    1) echo "native execution timed out: $prefix"; return 5 ;;
    *) echo "native execution could not start or be observed: $prefix"; return 6 ;;
  esac
}

native_run() {
  local drv=$1 alloc=$2 ir=$3 prefix=$4 result
  emit_obj "$drv" "$alloc" "$ir" "$prefix.o" "$prefix.obj.log"
  result=$?
  [ "$result" -eq 0 ] || return "$result"
  run_obj "$prefix.o" "$prefix"
}

echo "== 3. emit every fixture under pin and linear"
fixture_count=0
emitted=0
for dir in "$FIX_CG" "$FIX_RA"; do
  dir_count=0
  for ir in "$dir"/*.ir; do
    [ -f "$ir" ] || continue
    dir_count=$((dir_count + 1))
    fixture_count=$((fixture_count + 1))
    key=$(fixture_key "$ir")
    for alloc in pin linear; do
      prefix="$WORK/$key.$alloc"
      if emit_obj "$DRV" "$alloc" "$ir" "$prefix.o" "$prefix.obj.log"; then
        emitted=$((emitted + 1))
        echo "emitted: $key $alloc"
      else
        cat "$prefix.obj.log" 2>/dev/null || true
        fail "$key: $alloc did not emit a nonempty object"
      fi
    done
  done
  [ "$dir_count" -gt 0 ] || fail "no fixtures found in $dir"
done
echo "emission totals: $emitted/$((fixture_count * 2)) objects from $fixture_count fixtures"

echo "== 3a. carried and freshly solved liveness emit identical objects"
liveness_equal=0
for dir in "$FIX_CG" "$FIX_RA"; do
  for ir in "$dir"/*.ir; do
    [ -f "$ir" ] || continue
    key=$(fixture_key "$ir")
    prefix="$WORK/$key.solve"
    if IYI_NATIVE_LIVENESS=solve emit_obj "$DRV" linear "$ir" "$prefix.o" "$prefix.obj.log" &&
       [ -s "$WORK/$key.linear.o" ] && cmp -s "$WORK/$key.linear.o" "$prefix.o"; then
      liveness_equal=$((liveness_equal + 1))
    else
      cat "$prefix.obj.log" 2>/dev/null || true
      fail "$key: carried and freshly solved liveness produced different objects"
    fi
  done
done
echo "liveness identity: $liveness_equal/$fixture_count fixtures"

echo "== 3a. invalid liveness mode is refused"
first_ir=
for ir in "$FIX_RA"/*.ir; do
  [ -f "$ir" ] && { first_ir=$ir; break; }
done
if [ -z "$first_ir" ]; then
  fail "no fixture for liveness mode refusal"
else
  IYI_NATIVE_LIVENESS=other emit_obj "$DRV" linear "$first_ir" "$WORK/invalid-liveness.o" "$WORK/invalid-liveness.log"
  refusal=$?
  if [ "$refusal" -eq 1 ] && grep -Fq 'IYI_NATIVE_LIVENESS is other' "$WORK/invalid-liveness.log" &&
     grep -Fq 'carry and solve' "$WORK/invalid-liveness.log"; then
    echo "refused: IYI_NATIVE_LIVENESS=other, choices carry and solve"
  else
    cat "$WORK/invalid-liveness.log"
    fail "invalid liveness mode was not refused by name with its choices"
  fi
fi

# A fixture with neither a main nor a twin is not run: its checks read the machine code it becomes.
only_read() { [ ! -f "${1%.ir}.iyi" ] && ! grep -q '^define .*@main(' "$1"; }

echo "== 3b. compare macOS arm64 execution with hosted twins"
executed=0
mainless=0
if [ "$HOST_ID" = darwin-arm64 ]; then
  for tool in cc perl file; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      fail "required runtime tool is missing: $tool"
      exit 1
    fi
  done
  for dir in "$FIX_CG" "$FIX_RA"; do
    for ir in "$dir"/*.ir; do
      [ -f "$ir" ] || continue
      base=$(basename "$ir" .ir)
      key=$(fixture_key "$ir")
      if only_read "$ir"; then
        mainless=$((mainless + 1))
        echo "not run: $key has no main"
        continue
      fi
      iy="$dir/$base.iyi"
      hosted="$WORK/$key.hosted$EXE"
      if [ ! -f "$iy" ]; then
        fail "$ir has no equivalent $iy"
        continue
      fi
      if ! ./bin/iyi build -o "$(native_path "$hosted")" "$(native_path "$iy")" >"$WORK/$key.hosted.log" 2>&1; then
        cat "$WORK/$key.hosted.log"
        fail "$key: the hosted compiler does not build the twin"
        continue
      fi
      file "$hosted" || fail "$key: could not identify the hosted executable"
      if ! bounded_run 20 "$hosted" "$WORK/expect.$key"; then
        rm -f "$WORK/expect.$key.out" "$WORK/expect.$key.status"
        fail "$key: hosted execution timed out or could not be observed"
        continue
      fi
      printf 'hosted %s stdout (status %s):\n' "$key" "$(cat "$WORK/expect.$key.status")"
      cat "$WORK/expect.$key.out"
      printf '\n'
      for alloc in pin linear; do
        prefix="$WORK/$key.$alloc"
        if ! run_obj "$prefix.o" "$prefix"; then
          cat "$prefix.link.log" 2>/dev/null || true
          fail "$key: $alloc object could not be linked, signed, or run"
          continue
        fi
        file "$prefix.bin" || fail "$key: could not identify the $alloc executable"
        printf '%s %s stdout (status %s; strict signature passed):\n' "$key" "$alloc" "$(cat "$prefix.status")"
        cat "$prefix.out"
        printf '\n'
        if cmp -s "$prefix.out" "$WORK/expect.$key.out" &&
           cmp -s "$prefix.status" "$WORK/expect.$key.status"; then
          executed=$((executed + 1))
          echo "matched: $key $alloc"
        else
          fail "$key: the $alloc program differs from the hosted twin"
        fi
      done
    done
  done
  echo "execution totals: $executed/$(((fixture_count - mainless) * 2)) native comparisons"
else
  host_limited "Darwin objects are emitted but not linked or executed on $HOST_ID"
  echo "execution totals: 0/$((fixture_count * 2)) native comparisons (macOS arm64 only)"
fi

# Both independently emitted objects must exist before their bytes are compared.
echo "== 4. the linear allocator is deterministic"
det_fixtures=0
det_equal=0
for ir in "$FIX_RA"/*.ir; do
  [ -f "$ir" ] || continue
  det_fixtures=$((det_fixtures + 1))
  base=$(basename "$ir" .ir)
  first=0
  second=0
  if emit_obj "$DRV" linear "$ir" "$WORK/det1.$base.o" "$WORK/det1.$base.log"; then
    first=1
  else
    cat "$WORK/det1.$base.log" 2>/dev/null || true
  fi
  if emit_obj "$DRV" linear "$ir" "$WORK/det2.$base.o" "$WORK/det2.$base.log"; then
    second=1
  else
    cat "$WORK/det2.$base.log" 2>/dev/null || true
  fi
  if [ "$first" -eq 1 ] && [ "$second" -eq 1 ] &&
     cmp -s "$WORK/det1.$base.o" "$WORK/det2.$base.o"; then
    det_equal=$((det_equal + 1))
    echo "deterministic: $base"
  else
    fail "$base: two successful nonempty linear objects did not match"
  fi
done
[ "$det_fixtures" -gt 0 ] || fail "no register fixtures for determinism"
echo "determinism totals: $det_equal/$det_fixtures register fixtures"

echo "== 5. spill slots per fixture: the linear allocator uses no more than the reference"
# Prints the reference comparison and writes one "<fixture> <function> <slots>" row per linear function to $2.
# Returns 1 when linear spills more than the reference, 2 when a fixture cannot be measured.
spill_report() {
  local drv=$1 counts=$2 native_drv native_fixtures native_counts
  native_drv=$(native_path "$drv") || return 2
  native_fixtures=$(native_path "$FIX_RA") || return 2
  native_counts=$(native_path "$counts") || return 2
  "$PY" - "$native_drv" "$native_fixtures" "$native_counts" <<'PY'
import os
import re
import subprocess
import sys

drv, fixdir, counts_path = sys.argv[1], sys.argv[2], sys.argv[3]
names = sorted(name for name in os.listdir(fixdir)
               if name.endswith(".ir") and os.path.isfile(os.path.join(fixdir, name)))
bad = []
errors = []
strictly_fewer = 0
reported = 0
reference_total = 0
linear_total = 0
rows = []
if not names:
    errors.append(f"no register fixtures in {fixdir}")
for name in names:
    path = os.path.join(fixdir, name)
    base = name[:-3]
    with open(path, encoding="utf-8") as source:
        funcs = re.findall(r"^define [^@\n]*@([^\s(]+)\(", source.read(), re.M)
    if not funcs:
        errors.append(f"{name}: no functions found")
        print(f"{base}: spill slots INVALID")
        continue
    totals = {}
    per_function = {}
    for alloc in ("pin", "linear"):
        total = 0
        valid = True
        per_function[alloc] = []
        for fn in funcs:
            env = dict(os.environ, IYI_NATIVE_REGALLOC=alloc)
            try:
                out = subprocess.run([drv, "mir", path, fn], env=env,
                                     capture_output=True, text=True)
            except OSError as exc:
                errors.append(f"{name} {alloc} {fn}: could not run {drv}: {exc}")
                valid = False
                continue
            if out.returncode != 0:
                errors.append(f"{name} {alloc} {fn}: driver exited {out.returncode}: {out.stderr.strip()}")
                valid = False
                continue
            matches = re.findall(r"\bslots=(\d+)\b", out.stdout)
            if len(matches) != 1:
                errors.append(f"{name} {alloc} {fn}: expected one slots= value, found {len(matches)}")
                valid = False
                continue
            total += int(matches[0])
            per_function[alloc].append((fn, int(matches[0])))
        if valid:
            totals[alloc] = total
    if len(totals) != 2:
        print(f"{base}: spill slots INVALID")
        continue
    pin, lin = totals["pin"], totals["linear"]
    reported += 1
    reference_total += pin
    linear_total += lin
    rows.extend(f"{base} {fn} {count}" for fn, count in per_function["linear"])
    if lin < pin:
        strictly_fewer += 1
        verdict = "fewer"
    elif lin == pin:
        verdict = "NOT FEWER (equal; reason: the reference already spills nothing here)" if pin == 0 else "NOT FEWER (equal; reason: no interval fits a register it could not already reach)"
    else:
        verdict = "MORE"
        bad.append(base)
    print(f"{base}: spill slots reference={pin} linear={lin} ({verdict})")
print(f"spill totals: {reported}/{len(names)} fixtures; strictly fewer on {strictly_fewer}")
print(f"spill slot totals: reference={reference_total} linear={linear_total}")
with open(counts_path, "w", encoding="utf-8") as counts:
    for row in rows:
        counts.write(row + "\n")
for error in errors:
    print("INVALID: " + error)
if errors:
    sys.exit(2)
if bad:
    print("MORE SPILLS: " + " ".join(bad))
    sys.exit(1)
PY
}

# The table is exact: every measured function has one row with its count, and every row names a measured function.
check_slot_table() {
  "$PY" - "$(native_path "$1")" "$(native_path "$2")" <<'PY'
import re
import sys
from pathlib import Path


def rows(path, label):
    result = {}
    for number, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        fields = line.split()
        if len(fields) != 3 or not re.fullmatch(r"[0-9]+", fields[2]):
            raise ValueError(f"{label} line {number} is not '<fixture> <function> <slots>'")
        key = (fields[0], fields[1])
        if key in result:
            raise ValueError(f"{label} line {number} repeats {fields[0]} {fields[1]}")
        result[key] = int(fields[2])
    return result


try:
    measured = rows(sys.argv[1], "measured")
    table = rows(sys.argv[2], "table")
except (OSError, UnicodeError, ValueError) as exc:
    print(f"INVALID SLOT TABLE: {exc}")
    sys.exit(2)
bad = False
for fixture, fn in sorted(measured.keys() - table.keys()):
    print(f"MISSING ROW: {fixture} {fn} has no row in the table")
    bad = True
for fixture, fn in sorted(table.keys() - measured.keys()):
    print(f"STALE ROW: {fixture} {fn} names no measured function")
    bad = True
for fixture, fn in sorted(measured.keys() & table.keys()):
    spills, allowed = measured[(fixture, fn)], table[(fixture, fn)]
    if spills > allowed:
        print(f"MORE SLOTS: {fixture} {fn} spills {spills}, the table allows {allowed}")
        bad = True
    elif spills < allowed:
        print(f"LOWER THE CEILING: {fixture} {fn} spills {spills}, the table has {allowed}")
        bad = True
if bad:
    sys.exit(1)
print(f"slot table: {len(measured)} functions match the table exactly")
PY
}

slot_counts="$WORK/linear-slots.txt"
slot_report=$(spill_report "$DRV" "$slot_counts")
slot_status=$?
echo "$slot_report"
[ "$slot_status" -eq 0 ] || fail "spill report is invalid or linear spills more than pin"
echo "== 5b. the linear spill table is exact: every function, at its measured count"
check_slot_table "$slot_counts" "$FIX_RA/linear_slots.ceiling" || fail "the linear spill table does not match the measured spills"

# Each direction of the table is proven on a temporary copy, so no compiler change is needed to see it reject.
prove_table_case() {
  local name=$1 table=$2 expected=$3 log status
  log="$WORK/table-proof.$RANDOM.log"
  check_slot_table "$slot_counts" "$table" >"$log" 2>&1
  status=$?
  if [ "$status" -ne 1 ]; then
    cat "$log"
    fail "table proof '$name' was not rejected"
    return
  fi
  if grep -Fq "$expected" "$log"; then
    grep -F "$expected" "$log"
    echo "decisive: table proof '$name'"
  else
    cat "$log"
    fail "table proof '$name' was rejected for another reason"
  fi
}
awk 'BEGIN { done = 0 } !done && $3 > 0 { $3 = $3 - 1; done = 1 } { print }' "$FIX_RA/linear_slots.ceiling" >"$WORK/table-lowered.txt" || fail "could not write a table copy"
prove_table_case "lowered row" "$WORK/table-lowered.txt" "MORE SLOTS:"
awk 'NR == 1 { $3 = $3 + 1 } { print }' "$FIX_RA/linear_slots.ceiling" >"$WORK/table-raised.txt" || fail "could not write a table copy"
prove_table_case "raised row" "$WORK/table-raised.txt" "LOWER THE CEILING:"
awk 'NR > 1 { print }' "$FIX_RA/linear_slots.ceiling" >"$WORK/table-missing.txt" || fail "could not write a table copy"
prove_table_case "missing row" "$WORK/table-missing.txt" "MISSING ROW:"
{ cat "$FIX_RA/linear_slots.ceiling"; echo "stale_fixture stale_function 0"; } >"$WORK/table-stale.txt" || fail "could not write a table copy"
prove_table_case "stale row" "$WORK/table-stale.txt" "STALE ROW:"

# A mutant that still spills fewer than the reference passes the reference comparison, so the table alone judges it.
check_slot_mutant() {
  local drv=$1 counts="$WORK/mutant-slots.txt" report status
  report=$(spill_report "$drv" "$counts")
  status=$?
  echo "$report"
  case "$status" in
    0) ;;
    1) echo "decisive: the reference comparison already rejects this mutant"; return 1 ;;
    *) return 2 ;;
  esac
  echo "decisive: the reference comparison passes this mutant"
  check_slot_table "$counts" "$FIX_RA/linear_slots.ceiling"
  status=$?
  case "$status" in
    0) return 0 ;;
    1) echo "decisive: the exact table rejects this mutant"; return 1 ;;
    *) return 2 ;;
  esac
}

# Compare both liveness modes with the same driver, on every host. An emit
# failure invalidates the proof rather than counting as a caught mutation.
check_liveness_mutant() {
  local drv=$1 dir ir key result
  for dir in "$FIX_CG" "$FIX_RA"; do
    for ir in "$dir"/*.ir; do
      [ -f "$ir" ] || continue
      key=$(fixture_key "$ir")
      if ! IYI_NATIVE_LIVENESS=carry emit_obj "$drv" linear "$ir" "$WORK/liveness-carry.o" "$WORK/liveness-carry.log"; then
        cat "$WORK/liveness-carry.log"
        return 2
      fi
      if ! IYI_NATIVE_LIVENESS=solve emit_obj "$drv" linear "$ir" "$WORK/liveness-solve.o" "$WORK/liveness-solve.log"; then
        cat "$WORK/liveness-solve.log"
        return 2
      fi
      cmp -s "$WORK/liveness-carry.o" "$WORK/liveness-solve.o"
      result=$?
      if [ "$result" -eq 1 ]; then
        echo "liveness differs: $key"
        return 1
      elif [ "$result" -ne 0 ]; then
        echo "could not compare liveness objects: $key"
        return 2
      fi
    done
  done
  return 0
}

# A hand-built MIR block can end with an identity copy after a branch. Its
# removal changes fall-through, so compare the carried and fresh allocations.
check_liveness_graph_change() {
  local ignored=$1 exe="$WORK/liveness-graph-$RANDOM$EXE" result
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/liveness_changed_fallthrough.iyi")" >"$WORK/liveness-graph-build.log" 2>&1; then
    cat "$WORK/liveness-graph-build.log"
    return 2
  fi
  "$exe" >"$WORK/liveness-graph.log" 2>&1
  result=$?
  if [ "$result" -eq 0 ] && grep -Fq 'graph-change carry and solve match' "$WORK/liveness-graph.log"; then
    return 0
  fi
  if [ "$result" -eq 1 ] && grep -Fq 'carry and solve differ' "$WORK/liveness-graph.log"; then
    cat "$WORK/liveness-graph.log"
    return 1
  fi
  cat "$WORK/liveness-graph.log"
  return 2
}

# Each failure must name the edge it exercises; a build or startup error is
# invalid proof, not a detected liveness defect.
check_liveness_revisit_kind() {
  local ignored=$1 expected=$2 exe="$WORK/liveness-revisit-$RANDOM$EXE" result
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/liveness_revisit.iyi")" >"$WORK/liveness-revisit-build.log" 2>&1; then
    cat "$WORK/liveness-revisit-build.log"
    return 2
  fi
  "$exe" >"$WORK/liveness-revisit.log" 2>&1
  result=$?
  if [ "$result" -eq 0 ] && grep -Fq 'successor and self-edge revisits keep registers distinct' "$WORK/liveness-revisit.log"; then
    return 0
  fi
  if [ "$result" -eq 1 ] && grep -Fq "$expected" "$WORK/liveness-revisit.log"; then
    cat "$WORK/liveness-revisit.log"
    return 1
  fi
  cat "$WORK/liveness-revisit.log"
  return 2
}
check_liveness_successor() {
  check_liveness_revisit_kind "$1" 'successor revisit lost a live register'
}
check_liveness_self_edge() {
  check_liveness_revisit_kind "$1" 'self-edge revisit lost a live register'
}

# A check returns 0 for a passing driver, 1 for a detected mutation, and 2 for
# invalid setup. Each pristine predicate must pass before its mutant is built.
mutate() {
  local source=$1 destination=$2
  shift 2
  "$PY" - "$(native_path "$source")" "$(native_path "$destination")" "$@" <<'PY'
import sys
from pathlib import Path

path, out = sys.argv[1], sys.argv[2]
pairs = sys.argv[3:]
if not pairs or len(pairs) % 2:
    print("mutation requires OLD NEW pairs")
    sys.exit(2)
data = Path(path).read_bytes()
for old, new in zip(pairs[0::2], pairs[1::2]):
    old_bytes, new_bytes = old.encode("utf-8"), new.encode("utf-8")
    hits = data.count(old_bytes)
    if hits != 1:
        print(f"the text must occur exactly once (found {hits}): {old[:70]!r}")
        sys.exit(2)
    if old_bytes == new_bytes:
        print("PATCH CHANGED NOTHING")
        sys.exit(3)
    data = data.replace(old_bytes, new_bytes, 1)
Path(out).write_bytes(data)
PY
}

mutation_total=0
mutation_caught=0
prove_mutation() {
  # prove_mutation NAME FILE CHECK OLD NEW [OLD NEW ...]
  local name=$1 file=$2 check=$3 backup mut log result
  shift 3
  mutation_total=$((mutation_total + 1))
  log="$WORK/mutation.$mutation_total.log"
  if [ -e "$NATIVE_SIGNATURE_FAILURE_FILE" ]; then
    fail "mutation $name: a prior native signature check failed"
    return
  fi
  if ! "$check" "$DRV" >"$log" 2>&1; then
    cat "$log"
    fail "mutation $name: pristine driver did not pass its predicate"
    return
  fi
  backup="$WORK/backup.$mutation_total"
  if ! cp "$file" "$backup"; then
    fail "mutation $name: could not back up the original source"
    return
  fi
  RESTORE_FILE="$file"
  RESTORE_BACKUP="$backup"
  if ! mutate "$file" "$WORK/mutated.src" "$@"; then
    fail "mutation $name: the mutation could not be applied"
    restore_source || exit 1
    return
  fi
  if ! cp "$WORK/mutated.src" "$file"; then
    fail "mutation $name: could not install the mutant"
    restore_source || exit 1
    return
  fi
  mut="$WORK/mutant.$RANDOM$EXE"
  if ! build_driver "$mut"; then
    cat "$WORK/build.$(basename "$mut").log"
    fail "mutation $name: the mutant does not build, so it proves nothing"
    restore_source || exit 1
    return
  fi
  if ! "$mut" forms >"$WORK/mutant.$mutation_total.forms" 2>&1 ||
     [ ! -s "$WORK/mutant.$mutation_total.forms" ]; then
    cat "$WORK/mutant.$mutation_total.forms"
    fail "mutation $name: the mutant driver cannot run its independent forms command"
    restore_source || exit 1
    return
  fi
  "$check" "$mut" >"$log" 2>&1
  result=$?
  restore_source || exit 1
  if [ -e "$NATIVE_SIGNATURE_FAILURE_FILE" ]; then
    cat "$log"
    fail "mutation $name: a native executable failed signature verification"
  elif [ "$result" -eq 1 ]; then
    cat "$log"
    mutation_caught=$((mutation_caught + 1))
    echo "caught: $name"
  elif [ "$result" -eq 0 ]; then
    fail "mutation $name: NOT caught"
  else
    cat "$log"
    fail "mutation $name: invalid predicate or setup"
  fi
}

check_fixture_output() {
  local drv=$1 ir=$2 key prefix result
  [ -f "$ir" ] || { echo "missing fixture: $ir"; return 2; }
  key=$(fixture_key "$ir")
  prefix="$WORK/mut.$key"
  if [ ! -f "$WORK/expect.$key.out" ] || [ ! -f "$WORK/expect.$key.status" ]; then
    echo "missing hosted result for $key"
    return 2
  fi
  native_run "$drv" linear "$ir" "$prefix"
  result=$?
  case "$result" in
    0) ;;
    1) echo "native backend refused $key"; cat "$prefix.obj.log"; return 1 ;;
    5) echo "native execution timed out for $key"; return 1 ;;
    *) echo "invalid native execution for $key (status $result)"; cat "$prefix.link.log" 2>/dev/null || true; return 2 ;;
  esac
  for result in out status; do
    cmp -s "$prefix.$result" "$WORK/expect.$key.$result"
    case $? in
      0) ;;
      1) return 1 ;;
      *) echo "could not compare $result for $key"; return 2 ;;
    esac
  done
  return 0
}

# Preserve the complete combined corpus and both original pointer predicates.
check_linear_outputs() {
  local drv=$1 dir ir seen=0 result
  for dir in "$FIX_CG" "$FIX_RA"; do
    for ir in "$dir"/*.ir; do
      [ -f "$ir" ] || continue
      only_read "$ir" && continue
      seen=$((seen + 1))
      check_fixture_output "$drv" "$ir"
      result=$?
      [ "$result" -eq 0 ] || return "$result"
    done
  done
  [ "$seen" -gt 0 ] || return 2
}
check_pointer_output() {
  check_fixture_output "$1" "$FIX_RA/pointer_fp_call.ir"
}
check_pointer_flag_output() {
  check_fixture_output "$1" "$FIX_RA/pointer_flag_fp.ir"
}

# A collector mutant is caught only by the named refusal, not by an unrelated
# driver or setup error. On macOS retain the original pointer predicate too.
check_collector() {
  local drv=$1 ir=$2 pointer_check=$3 prefix result pointer_result
  prefix="$WORK/collector.$(basename "$ir" .ir)"
  emit_obj "$drv" linear "$ir" "$prefix.o" "$prefix.obj.log"
  result=$?
  if [ "$result" -eq 0 ]; then
    if [ "$HOST_ID" = darwin-arm64 ]; then
      "$pointer_check" "$drv" || return 2
    fi
    return 0
  fi
  if [ "$result" -ne 1 ] ||
     ! grep -Fq "regalloc: collector constraint: a pointer-carrying value" "$prefix.obj.log"; then
    echo "collector check failed without the collector-constraint refusal"
    cat "$prefix.obj.log" 2>/dev/null || true
    return 2
  fi
  if [ "$HOST_ID" = darwin-arm64 ]; then
    "$pointer_check" "$drv"
    pointer_result=$?
    if [ "$pointer_result" -ne 1 ] ||
       ! grep -Fq "regalloc: collector constraint: a pointer-carrying value" "$WORK/mut.$(fixture_key "$ir").obj.log"; then
      echo "original pointer predicate did not observe the collector refusal"
      return 2
    fi
  fi
  grep -F "regalloc: collector constraint: a pointer-carrying value" "$prefix.obj.log"
  return 1
}
check_pointer_collector() {
  check_collector "$1" "$FIX_RA/pointer_fp_call.ir" check_pointer_output
}
check_pointer_flag_collector() {
  check_collector "$1" "$FIX_RA/pointer_flag_fp.ir" check_pointer_flag_output
}

# Require a dying arithmetic source to share its result, a predecessor's
# phi copy to disappear, and no identity copies to reach the encoder.
check_coalescing() {
  local drv=$1 out="$WORK/coalescing.mir"
  [ -x "$drv" ] || return 2
  if ! "$drv" mir "$FIX_RA/diamond.ir" pick >"$out" 2>&1; then
    echo "could not emit the coalescing fixture"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()
if not text.startswith("function pick\n"):
    print("invalid MIR for coalescing")
    sys.exit(2)
identity = re.search(r"^  (?:Mov|FMov)/64f? (x\d+|d\d+), \1$", text, re.M)
shared = re.search(r"^  AddImm/64 (x\d+), \1 #imm=5$", text, re.M)
then = re.search(r"^block 1 then\n(.*?)(?=^block )", text, re.M | re.S)
join = re.search(r"^block 3 join\n(.*)", text, re.M | re.S)
if then is None or join is None:
    print("invalid diamond MIR blocks")
    sys.exit(2)
phi = re.search(r"^  Eor/64 (x\d+),[^\n]*\n  B/64", then.group(1), re.M)
merged = re.search(r"^  Add/64 (x\d+), (x\d+),", join.group(1), re.M)
if identity or not shared or not phi or not merged or phi.group(1) != merged.group(2):
    print("coalescing or identity removal is missing")
    sys.exit(1)
print("coalescing: dying source and phi copy share a register; no identity moves")
PY
}

# This direct MIR fixture has a lower-numbered free register at the copy. Only
# the copy preference gives the result its source's register.
check_copy_hint() {
  local ignored=$1 exe="$WORK/copy-hint-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/copy_hint.iyi")" >"$WORK/copy-hint.log" 2>&1; then
    cat "$WORK/copy-hint.log"
    return 2
  fi
  if ! line=$("$exe"); then
    echo "copy hint fixture could not run"
    return 2
  fi
  if [ "$line" != 11 ]; then
    echo "copy preference did not coalesce the links the rounds of coalescing leave: $line instructions remain, 11 expected"
    return 1
  fi
  echo "copy preference: the links left after the rounds of coalescing share their source's register"
}

check_copy_class() {
  local ignored=$1 exe="$WORK/copy-class-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/copy_class.iyi")" >"$WORK/copy-class.log" 2>&1; then
    cat "$WORK/copy-class.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "general float 3" ]; then
    echo "a move between a general and a floating-point value was coalesced or lost: $line"
    return 1
  fi
  echo "copy class: a general and a floating-point value keep registers of their own files"
}
if ! check_copy_class "$DRV" >"$WORK/copy_class.pristine.log" 2>&1; then
  cat "$WORK/copy_class.pristine.log"
  fail "copy class fixture"
else
  cat "$WORK/copy_class.pristine.log"
fi

# A copy whose source dies at it and whose destination is redefined while the source's next value lives must not merge,
# for either instruction set whatever the host: the fixture builds the MIR for both and counts the merges.
check_copy_redefined() {
  local ignored=$1 exe="$WORK/copy-redefined-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/copy_redefined.iyi")" >"$WORK/copy-redefined.log" 2>&1; then
    cat "$WORK/copy-redefined.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "merged aarch64 1 amd64 1" ]; then
    echo "a copy whose destination is redefined while its source lives was merged, or the other copy was not: $line"
    return 1
  fi
  echo "copy redefined: a destination redefined while its source lives keeps its own register, on aarch64 and amd64"
}
if ! check_copy_redefined "$DRV" >"$WORK/copy_redefined.pristine.log" 2>&1; then
  cat "$WORK/copy_redefined.pristine.log"
  fail "copy redefined fixture"
else
  cat "$WORK/copy_redefined.pristine.log"
fi

# A store to a spill slot that its own block stores to again, with no read of the slot and no way out of the block between
# the two, is dropped (a call is no way out: a spill slot is the allocator's own); a load, a branch, another block, a
# slot whose value has a register all keep it. For either instruction set whatever the host.
check_spill_store_overwritten() {
  local ignored=$1 exe="$WORK/spill-store-overwritten-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_store_overwritten.iyi")" >"$WORK/spill-store-overwritten.log" 2>&1; then
    cat "$WORK/spill-store-overwritten.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 1 2 2 1 1 2 1 2 amd64 1 2 2 1 1 2 1 2" ]; then
    echo "a spill store was dropped that something reads, or one that nothing reads was kept: $line"
    return 1
  fi
  echo "spill stores: an overwritten store is dropped and no other, on aarch64 and amd64"
}
if ! check_spill_store_overwritten "$DRV" >"$WORK/spill_store_overwritten.pristine.log" 2>&1; then
  cat "$WORK/spill_store_overwritten.pristine.log"
  fail "spill store fixture"
else
  cat "$WORK/spill_store_overwritten.pristine.log"
fi

# Values that cross a call in caller-saved registers are saved before it and reloaded after it, for either instruction
# set whatever the host: the fixture allocates MIR with more crossing values than callee-saved registers and walks the
# result by the calling convention alone.
check_caller_saved_cross() {
  local ignored=$1 exe="$WORK/caller-saved-cross-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/caller_saved_cross.iyi")" >"$WORK/caller-saved-cross.log" 2>&1; then
    cat "$WORK/caller-saved-cross.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 0 saved amd64 0 saved" ]; then
    echo "a value in a caller-saved register is read after a call without being reloaded, or none was saved: $line"
    return 1
  fi
  echo "caller-saved crossing: every value kept in a caller-saved register over a call is saved and reloaded, on aarch64 and amd64"
}
if ! check_caller_saved_cross "$DRV" >"$WORK/caller_saved_cross.pristine.log" 2>&1; then
  cat "$WORK/caller_saved_cross.pristine.log"
  fail "caller-saved crossing fixture"
else
  cat "$WORK/caller_saved_cross.pristine.log"
fi

# Values that never live together share a spill slot, none that do, and none in a function with unwind edges. For either
# instruction set whatever the host: the fixture allocates two waves of values and runs the result.
check_spill_share() {
  local ignored=$1 exe="$WORK/spill-share-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_share.iyi")" >"$WORK/spill-share.log" 2>&1; then
    cat "$WORK/spill-share.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 0 shared 0 own amd64 0 shared 0 own" ]; then
    echo "a spill slot is shared by values that live together, or not by values that do not: $line"
    return 1
  fi
  echo "spill slots: a value takes the slot of one that ended before it, on aarch64 and amd64"
}
if ! check_spill_share "$DRV" >"$WORK/spill_share.pristine.log" 2>&1; then
  cat "$WORK/spill_share.pristine.log"
  fail "spill slot sharing fixture"
else
  cat "$WORK/spill_share.pristine.log"
fi

# A spilled value copied into another, where the two never live at once, shares its slot and the copy is nothing.
check_spill_join() {
  local ignored=$1 exe="$WORK/spill-join-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_join.iyi")" >"$WORK/spill-join.log" 2>&1; then
    cat "$WORK/spill-join.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 0 6 amd64 0 11" ]; then
    echo "a copy between spilled values that never live together moves one, or values that do share a slot: $line"
    return 1
  fi
  echo "spill joins: a copy between spilled values that never live together is nothing, on aarch64 and amd64"
}
if ! check_spill_join "$DRV" >"$WORK/spill_join.pristine.log" 2>&1; then
  cat "$WORK/spill_join.pristine.log"
  fail "spill slot joining fixture"
else
  cat "$WORK/spill_join.pristine.log"
fi

# x86-64's layout: no jump to where the next block begins, padding at a loop's head alone, and the slot named most
# where its offset is one byte.
check_x86_layout() {
  local ignored=$1 exe="$WORK/x86-layout-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/x86_layout.iyi")" >"$WORK/x86-layout.log" 2>&1; then
    cat "$WORK/x86-layout.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "2 0 true false true" ]; then
    echo "a jump to the next block is written, padding is put where no loop begins, or a hot slot lies far: $line"
    return 1
  fi
  echo "x86-64 layout: jumps to the next block gone, loop heads alone aligned, the hot slot within one byte"
}
if ! check_x86_layout "$DRV" >"$WORK/x86_layout.pristine.log" 2>&1; then
  cat "$WORK/x86_layout.pristine.log"
  fail "x86-64 layout fixture"
else
  cat "$WORK/x86_layout.pristine.log"
fi

# On Windows a variable that starts as zero lies in .bss, which takes no bytes of the image's file.
check_coff_bss() {
  local drv=$1 obj="$WORK/coff-bss-$RANDOM.obj" section
  if ! "$drv" obj "$(native_path "$REPO/bench/fixtures/native_x86_size/bss.ir")" "$(native_path "$obj")" >"$WORK/coff-bss.log" 2>&1; then
    cat "$WORK/coff-bss.log"
    return 2
  fi
  section=$("$PY" - "$(native_path "$obj")" <<'PY'
import struct, sys
b = open(sys.argv[1], "rb").read()
symbols, count = struct.unpack_from("<II", b, 8)
i = 0
while i < count:
    at = symbols + 18 * i
    if b[at : at + 8].rstrip(b"\0") == b"held":
        number = struct.unpack_from("<h", b, at + 12)[0]
        print(b[20 + 40 * (number - 1) : 28 + 40 * (number - 1)].rstrip(b"\0").decode())
    i += 1 + b[at + 17]
PY
  )
  section=${section%$'\r'}
  if [ "$section" != .bss ]; then
    echo "a variable that starts as zero is in '$section' of a COFF object"
    return 1
  fi
  echo "coff: a variable that starts as zero lies in .bss"
}
if ! check_coff_bss "$DRV" >"$WORK/coff_bss.pristine.log" 2>&1; then
  cat "$WORK/coff_bss.pristine.log"
  fail "COFF zero variable fixture"
else
  cat "$WORK/coff_bss.pristine.log"
fi

# On x86_64 the two scratch registers serve spill reloads only: a function that spills nothing allocates them like the others,
# and one that spills keeps them for its reloads.
check_scratch_free() {
  local ignored=$1 exe="$WORK/scratch-free-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/scratch_free.iyi")" >"$WORK/scratch-free.log" 2>&1; then
    cat "$WORK/scratch-free.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "amd64 kept scratch kept scratch spilled no-scratch spilled no-scratch spilled no-scratch" ]; then
    echo "a function that spills nothing did not get the scratch registers, or one that spills lost them: $line"
    return 1
  fi
  echo "scratch registers: a function that spills nothing allocates them, one that spills keeps them for its reloads"
}
if ! check_scratch_free "$DRV" >"$WORK/scratch_free.pristine.log" 2>&1; then
  cat "$WORK/scratch_free.pristine.log"
  fail "scratch-free fixture"
else
  cat "$WORK/scratch_free.pristine.log"
fi

# A 16-byte value has a register ahead of every other one, and a slot and accesses of 16 bytes where it has none.
check_wide_spill() {
  local ignored=$1 exe="$WORK/wide-spill-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/wide_spill.iyi")" >"$WORK/wide-spill.log" 2>&1; then
    cat "$WORK/wide-spill.log"
    return 2
  fi
  line="$(IYI_NATIVE_REGALLOC=linear "$exe" 2>&1) | $(IYI_NATIVE_REGALLOC=pin "$exe" 2>&1)"
  if [ "$line" != "homes 3 slots 0 narrow 0 whole 0; homes 3 slots 0 narrow 0 whole 0 | homes 0 slots 48 narrow 0 whole 4; homes 0 slots 48 narrow 0 whole 4" ]; then
    echo "a 16-byte value was spilled for a narrower one, or half of one was: $line"
    return 1
  fi
  echo "16-byte values: a register before every other value, and slots and accesses of 16 bytes without one"
}
if ! check_wide_spill "$DRV" >"$WORK/wide_spill.pristine.log" 2>&1; then
  cat "$WORK/wide_spill.pristine.log"
  fail "wide spill fixture"
else
  cat "$WORK/wide_spill.pristine.log"
fi

# A store of a register to a spill slot is no store when the register was loaded from the slot or stored to it and neither
# has changed since.
check_spill_store_redundant() {
  local ignored=$1 exe="$WORK/spill-store-redundant-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_store_redundant.iyi")" >"$WORK/spill-store-redundant.log" 2>&1; then
    cat "$WORK/spill-store-redundant.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 0 1 1 1 1 2 0 1 1 0 1 amd64 0 1 1 1 1 2 0 1 1 0 1" ]; then
    echo "a spill store was dropped that stores something new, or one that stores what the slot holds was kept: $line"
    return 1
  fi
  echo "redundant spill stores: a store of what the slot holds is dropped and no other, on aarch64 and amd64"
}
if ! check_spill_store_redundant "$DRV" >"$WORK/spill_store_redundant.pristine.log" 2>&1; then
  cat "$WORK/spill_store_redundant.pristine.log"
  fail "redundant spill store fixture"
else
  cat "$WORK/spill_store_redundant.pristine.log"
fi

# A value that lives across a call only a branch can skip is kept in a caller-saved register and saved around the call, so
# the function saves no callee-saved register; across a call in a loop every run enters it takes a callee-saved one. Across one call
# a run it takes one on amd64, and on aarch64 only where that goes in a pair: alone it costs as much as saving the value (check_lone_save).
# A loop a branch skips counts as half a run. Behind a branch in a loop that is
# entered at the test at its end, and on a way said to be hardly ever gone, the call is saved around too. A
# loop that asks at its head whether it goes on makes its call every turn, and a call ahead of a loop is none that is rarely made.
check_cold_cross() {
  local ignored=$1 exe="$WORK/cold-cross-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/cold_cross.iyi")" >"$WORK/cold-cross.log" 2>&1; then
    cat "$WORK/cold-cross.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 0 saved 0 saved 0 saved 1 none 0 saved 0 saved 1 none 0 saved amd64 0 saved 1 none 0 saved 1 none 0 saved 0 saved 1 none 1 none" ]; then
    echo "a call behind a branch did not leave the callee-saved registers alone, or a call every run makes did not use one: $line"
    return 1
  fi
  echo "cold crossing: a value across a call behind a branch is saved around it; across a call every turn of a loop makes it takes a callee-saved register, on aarch64 and amd64; across one every run makes, on amd64"
}
if ! check_cold_cross "$DRV" >"$WORK/cold_cross.pristine.log" 2>&1; then
  cat "$WORK/cold_cross.pristine.log"
  fail "cold crossing fixture"
else
  cat "$WORK/cold_cross.pristine.log"
fi

# A floating sum a loop writes and carries past calls lives in a caller-saved register on amd64, its slot written once
# behind the sum and read behind each call (write_through); the other load is the step the loop only reads. In its slot it
# was read at every turn behind the store of the turn before. aarch64 has callee-saved floating registers and takes one.
check_loop_float_cross() {
  local ignored=$1 exe="$WORK/loop-float-cross-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/loop_float_cross.iyi")" >"$WORK/loop-float-cross.log" 2>&1; then
    cat "$WORK/loop-float-cross.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 0 0 0 amd64 0 1 5" ]; then
    echo "a sum a loop carries past calls was left in its slot, or a turn read another value than the last sum: $line"
    return 1
  fi
  echo "loop floats: a sum carried past calls keeps a caller-saved register on amd64, its slot written behind it and read behind each call"
}
if ! check_loop_float_cross "$DRV" >"$WORK/loop_float_cross.pristine.log" 2>&1; then
  cat "$WORK/loop_float_cross.pristine.log"
  fail "loop floating crossing fixture"
else
  cat "$WORK/loop_float_cross.pristine.log"
fi

# A branch is rel8 where its target is within a byte's reach and rel32 where it is not (amd64/encode_fn.iyi).
check_short_branch() {
  local ignored=$1 exe="$WORK/short-branch-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/short_branch.iyi")" >"$WORK/short-branch.log" 2>&1; then
    cat "$WORK/short-branch.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "branches 0" ]; then
    echo "a branch took a form that does not reach or is longer than it need be: $line"
    return 1
  fi
  echo "short branches: rel8 up to the byte's reach and rel32 beyond"
}
if ! check_short_branch "$DRV" >"$WORK/short_branch.pristine.log" 2>&1; then
  cat "$WORK/short_branch.pristine.log"
  fail "short branch fixture"
else
  cat "$WORK/short_branch.pristine.log"
fi

# Random functions, allocated and walked: every read finds in its register the write its value holds.
check_allocation_walk() {
  local ignored=$1 exe="$WORK/allocation-walk-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/allocation_walk.iyi")" >"$WORK/allocation-walk.log" 2>&1; then
    cat "$WORK/allocation-walk.log"
    return 2
  fi
  if ! line=$("$exe" 2>&1); then
    printf '%s\n' "$line" | head -n 3
    echo "the allocation of a random function did not finish"
    return 1
  fi
  printf '%s\n' "$line" | head -n 4
  case "$line" in
    "reads 10253873 wrong 0"*) echo "allocation walk: 3003 random functions keep every value, on aarch64 and amd64" ;;
    *" wrong 0"*) echo "the walk is not the one this gate knows"; return 2 ;;
    *) return 1 ;;
  esac
}
if ! check_allocation_walk "$DRV" >"$WORK/allocation_walk.pristine.log" 2>&1; then
  cat "$WORK/allocation_walk.pristine.log"
  fail "allocation walk fixture"
else
  cat "$WORK/allocation_walk.pristine.log"
fi

# A copy between two spilled values moves nothing when they share a slot and is a load and a store when they do not.
check_spill_copy_slots() {
  local ignored=$1 exe="$WORK/spill-copy-slots-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_copy_slots.iyi")" >"$WORK/spill-copy-slots.log" 2>&1; then
    cat "$WORK/spill-copy-slots.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "aarch64 2 0 amd64 2 0" ]; then
    echo "a copy between spilled values of different slots was dropped, or one of a shared slot was kept: $line"
    return 1
  fi
  echo "spill copies: a copy between two slots is a load and a store, one within a slot is dropped, on aarch64 and amd64"
}
if ! check_spill_copy_slots "$DRV" >"$WORK/spill_copy_slots.pristine.log" 2>&1; then
  cat "$WORK/spill_copy_slots.pristine.log"
  fail "spill copy slots fixture"
else
  cat "$WORK/spill_copy_slots.pristine.log"
fi

# The peephole reads a copy through its source only while nothing has written the source: a call clobbers the caller-saved
# registers of either convention, so a compare after it must still read the copy. The fixture builds the MIR and runs the
# peephole under the System V and the Win64 clobber sets, on any host.
check_peephole_call_clobber() {
  local ignored=$1 exe="$WORK/peephole-call-clobber-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/peephole_call_clobber.iyi")" >"$WORK/peephole-call-clobber.log" 2>&1; then
    cat "$WORK/peephole-call-clobber.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "sysv 3 win64 3 rbx 3" ]; then
    echo "a copy was read through its source after a call clobbered the source: $line"
    return 1
  fi
  echo "peephole: a copy is not read through a source a call clobbered, under the System V and the Win64 convention"
}
if ! check_peephole_call_clobber "$DRV" >"$WORK/peephole_call_clobber.pristine.log" 2>&1; then
  cat "$WORK/peephole_call_clobber.pristine.log"
  fail "peephole call clobber fixture"
else
  cat "$WORK/peephole_call_clobber.pristine.log"
fi

# An update of a value in memory by one instruction is as wide as the memory, or nothing asks for more than its low half, and
# nothing else touches the value meanwhile.
check_memory_update() {
  local ignored=$1 exe="$WORK/memory-update-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/memory_update.iyi")" >"$WORK/memory-update.log" 2>&1; then
    cat "$WORK/memory-update.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != $'4 2 4 2\n1 1 1 3 3' ]; then
    echo "updates in memory: got $line, expected 4 2 4 2 and 1 1 1 3 3"
    return 1
  fi
  echo "peephole: an update in memory does what the instructions it stands for did"
}
if ! check_memory_update "$DRV"; then
  fail "memory update fixture"
fi

# `test $mask, r` is as short as the mask allows, and no shorter: its sign flag is the wide value's.
check_mask_width() {
  local ignored=$1 exe="$WORK/mask-width-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/mask_width.iyi")" >"$WORK/mask-width.log" 2>&1; then
    cat "$WORK/mask-width.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "1 1 4 4 4 4w 4w 4w" ]; then
    echo "masks: got $line, expected 1 1 4 4 4 4w 4w 4w"
    return 1
  fi
  echo "encoder: a mask is tested at the narrowest width that keeps its flags"
}
if ! check_mask_width "$DRV"; then
  fail "mask width fixture"
fi

# A constant stored through an address, and a register whose first write is in a loop: functions built by hand, since whether a
# program leaves either to these passes changes with every rule before them.
check_placed() {
  local ignored=$1 exe="$WORK/placed-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/placed.iyi")" >"$WORK/placed.log" 2>&1; then
    cat "$WORK/placed.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "1:32:-7:2 1:32:-7:1 1 0" ]; then
    echo "addresses and saves: got $line, expected 1:32:-7:2 1:32:-7:1 1 0"
    return 1
  fi
  echo "peephole: a stored constant keeps both distances; frame: a save is not placed in a loop"
}
if ! check_placed "$DRV"; then
  fail "stored constant and save placement fixture"
fi

# The fall-through edge keeps v live through carry. The selector ends every block it emits for a reachable IR block
# with a terminator, so no IR fixture reaches the edge. This hand-built MIR does: carry falls into use, which reads v.
# Without the edge, w takes v's register inside carry.
check_fallthrough_liveness() {
  local ignored=$1 exe="$WORK/fallthrough-liveness-$RANDOM$EXE"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/fallthrough_liveness.iyi")" \
       >"$WORK/fallthrough-liveness.log" 2>&1; then
    cat "$WORK/fallthrough-liveness.log"
    return 2
  fi
  if ! "$exe" >"$WORK/fallthrough-liveness.mir" 2>&1; then
    cat "$WORK/fallthrough-liveness.mir"
    echo "the fall-through liveness fixture could not run"
    return 2
  fi
  "$PY" - "$(native_path "$WORK/fallthrough-liveness.mir")" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
if not text.startswith("function fallthrough\n"):
    print("INVALID: not the fall-through fixture's MIR")
    sys.exit(2)
blocks = {}
number = None
for line in text.splitlines():
    match = re.match(r"^block (\d+) (\S+)$", line)
    if match:
        number = int(match.group(1))
        blocks[number] = (match.group(2), [])
    elif number is not None and line.startswith("  "):
        blocks[number][1].append(line.strip())
if [blocks.get(i, ("", []))[0] for i in range(4)] != ["entry", "carry", "use", "definer"]:
    print("INVALID: the fall-through fixture's blocks changed")
    sys.exit(2)
carry, reader, definer = blocks[1][1], blocks[2][1], blocks[3][1]
terminators = ("B/", "Bcond/", "Cbz/", "Cbnz/", "Tbz/", "Tbnz/", "Ret/", "BrTable/", "Brk/")
made = re.match(r"^MovImm/64 (x\d+) #imm=9$", carry[0]) if carry else None
written = re.match(r"^MovImm/64 (x\d+) #imm=7$", definer[0]) if definer else None
read = re.match(r"^AddImm/64 x\d+, (x\d+) #imm=1$", reader[0]) if reader else None
if (not (made and written and read) or carry[-1].startswith(terminators)
        or not reader[-1].startswith("Ret/") or definer[-1] != "B/64 target=1"):
    print("INVALID: the fall-through fixture lost its shape")
    sys.exit(2)
w, v = made.group(1), read.group(1)
if written.group(1) != v:
    print(f"decisive: v has two homes, {written.group(1)} in definer and {v} in use")
    sys.exit(1)
if w == v:
    print(f"decisive: w and v share {v}; v is live through carry only by the fall-through edge")
    sys.exit(1)
print(f"fall-through liveness: v is {v} in definer and use; w is {w} in carry")
PY
}

# The live-row fixture builds one MIR shape twice: v is live into and out of carry, laid out before v's definer, and
# carry never reads v. live_in has v at bit 0 of its rows, high_bit at bit 63. Only carry's live-in row keeps v live
# through carry; without it, or without a word's highest bit, w or sink takes v's register.
check_live_row_bits() {
  local ignored=$1 exe="$WORK/live-row-bits-$RANDOM$EXE"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/live_row_bits.iyi")" \
       >"$WORK/live-row-bits.log" 2>&1; then
    cat "$WORK/live-row-bits.log"
    return 2
  fi
  if ! "$exe" >"$WORK/live-row-bits.mir" 2>&1; then
    cat "$WORK/live-row-bits.mir"
    echo "the live-row fixture could not run"
    return 2
  fi
  "$PY" - "$(native_path "$WORK/live-row-bits.mir")" <<'PY'
import re
import sys
from pathlib import Path

functions = {}
blocks = None
for line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
    match = re.match(r"^function (\S+)$", line)
    if match:
        blocks = functions.setdefault(match.group(1), {})
        continue
    match = re.match(r"^block (\d+) (\S+)$", line)
    if match and blocks is not None:
        number = int(match.group(1))
        blocks[number] = (match.group(2), [])
    elif blocks and line.startswith("  "):
        blocks[max(blocks)][1].append(line.strip())
if list(functions) != ["live_in", "high_bit"]:
    print(f"INVALID: the live-row fixture's functions changed: {list(functions)}")
    sys.exit(2)
status = 0
for name, blocks in functions.items():
    if [blocks.get(i, ("", []))[0] for i in range(4)] != ["entry", "carry", "use", "definer"]:
        print(f"INVALID: {name}'s blocks changed")
        sys.exit(2)
    carry, reader, definer = blocks[1][1], blocks[2][1], blocks[3][1]
    written = re.match(r"^MovImm/64 (x\d+) #imm=7$", definer[0]) if definer else None
    read = re.match(r"^AddImm/64 x\d+, (x\d+) #imm=1$", reader[0]) if reader else None
    made = re.match(r"^MovImm/64 (x\d+) #imm=9$", carry[0]) if carry else None
    summed = re.match(r"^AddImm/64 (x\d+), x\d+ #imm=1$", carry[1]) if len(carry) > 1 else None
    if (not (written and read and made and summed) or carry[-1] != "B/64 target=2"
            or not reader[-1].startswith("Ret/") or definer[-1] != "B/64 target=1"):
        print(f"INVALID: {name} lost its shape")
        sys.exit(2)
    v = read.group(1)
    if written.group(1) != v:
        print(f"decisive: {name}'s v has two homes, {written.group(1)} in definer and {v} in use")
        status = 1
    elif v in (made.group(1), summed.group(1)):
        print(f"decisive: {name}: carry writes {v}, v's register, while v is live through it")
        status = 1
    else:
        print(f"{name}: v is {v} in definer and use; carry writes {made.group(1)} and {summed.group(1)}")
sys.exit(status)
PY
}

check_fpr_frame() {
  local ignored=$1 exe="$WORK/fpr-frame-$RANDOM$EXE" values
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/fpr_frame_probe.iyi")" >"$WORK/fpr-frame.log" 2>&1; then
    cat "$WORK/fpr-frame.log"
    return 2
  fi
  if ! values=$("$exe" "$(native_path "$FIX_RA/fp_callee_saved.ir")"); then
    echo "invalid FPR frame probe"
    return 2
  fi
  "$PY" - "$values" <<'PY'
import sys
try:
    expected, saved, missing, returns, asm_d9, frame = map(int, sys.argv[1].split())
except ValueError:
    print("invalid FPR frame probe output")
    sys.exit(2)
if not expected & 2 or not asm_d9 or returns < 2 or frame % 16:
    print("FPR fixture lacks an asm d9 definition, aligned frame, or two returns")
    sys.exit(2)
if expected & ~saved or missing:
    print("a physically defined callee-saved FPR is missing a save or restore")
    sys.exit(1)
print("FPR frame: all physical definitions saved and restored")
PY
}

check_fpr_output() {
  check_fixture_output "$1" "$FIX_RA/fp_callee_saved.ir"
}

check_typed_float_load() {
  local drv=$1 out="$WORK/fp-load-call.mir"
  if ! "$drv" mir "$FIX_RA/fp_load_call.ir" loaded >"$out" 2>&1; then
    echo "invalid typed floating-load MIR"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import re
import sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
if not text.startswith("function loaded\n") or "  Bl/" not in text:
    print("invalid loaded-double fixture")
    sys.exit(2)
before, after = text.split("  Bl/", 1)
load = re.search(r"^  Ldr/64f (d(?:8|9|1[0-5])),", before, re.M)
if (not load or re.search(r"^  (?:StrFrame|LdrFrame)/64f", text, re.M)
        or not re.search(r"^  FAdd/64f \w+, " + load.group(1) + r",", after, re.M)):
    print("typed floating load was not kept in a callee-saved FPR")
    sys.exit(1)
print("typed floating load stays in a callee-saved FPR across the call")
PY
}

check_typed_abi_fprs() {
  local drv=$1 param="$WORK/fp-param-call.mir" result="$WORK/fp-result-call.mir"
  if ! "$drv" mir "$FIX_RA/fp_param_call.ir" parameter >"$param" 2>&1 ||
     ! "$drv" mir "$FIX_RA/fp_result_call.ir" result >"$result" 2>&1; then
    echo "invalid typed ABI FPR MIR"
    return 2
  fi
  "$PY" - "$param" "$result" <<'PY'
import re
import sys
from pathlib import Path
for path, name, before_calls in ((sys.argv[1], "parameter", 0), (sys.argv[2], "result", 1)):
    text = Path(path).read_text()
    if not text.startswith("function " + name + "\n"):
        print("invalid typed ABI FPR fixture")
        sys.exit(2)
    pieces = text.split("  Bl/")
    if len(pieces) <= before_calls + 1:
        print("missing required call")
        sys.exit(2)
    copy = re.search(r"^  FMov/64f (d(?:8|9|1[0-5])), d0$", pieces[before_calls], re.M)
    if (not copy or re.search(r"^  (?:StrFrame|LdrFrame)/64f", text, re.M)
            or not re.search(r"^  Fcvtzs/64f \w+, " + copy.group(1), pieces[before_calls + 1], re.M)):
        print(name + " did not retain its typed FPR across the call")
        sys.exit(1)
print("typed FPR parameter and call result stay in callee-saved registers")
PY
}

check_typed_fpr_provenance() {
  local ignored=$1 exe="$WORK/typed-provenance-$RANDOM$EXE" values
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/fpr_typed_provenance.iyi")" >"$WORK/typed-provenance.log" 2>&1; then
    cat "$WORK/typed-provenance.log"
    return 2
  fi
  values=$("$exe") || return 2
  "$PY" - "$values" <<'PY'
import sys
try:
    pointer, select, phi, arithmetic, load, constant, conversion = map(int, sys.argv[1].split())
except ValueError:
    print("invalid typed provenance fixture output")
    sys.exit(2)
if (pointer, select, phi) != (-1, -1, -1) or any(not 40 <= r <= 47 for r in (arithmetic, load, constant, conversion)):
    print("typed floating provenance did not distinguish bit copies from numeric values")
    sys.exit(1)
print("pointer copies and selects spill; typed float results keep callee-saved FPRs")
PY
}

check_asm_callee_saved() {
  local drv=$1 prefix="$WORK/asm-callee" result
  [ -f "$WORK/expect.native_cg.asm_clobber.out" ] || return 2
  native_run "$drv" linear "$FIX_CG/asm_clobber.ir" "$prefix"
  result=$?
  [ "$result" -eq 0 ] || return 2
  cmp -s "$prefix.status" "$WORK/expect.native_cg.asm_clobber.status" || return 2
  if ! cmp -s "$prefix.out" "$WORK/expect.native_cg.asm_clobber.out"; then
    echo "callee clobber changed the caller's output"
    return 1
  fi
  echo "callee-saved asm clobber preserves the caller's output"
}

check_pointer_boundary() {
  local drv=$1 name=$2 boundary=$3 out="$WORK/$2.boundary.mir"
  if ! "$drv" mir "$FIX_RA/$name.ir" hold >"$out" 2>&1; then
    echo "invalid pointer boundary MIR"
    return 2
  fi
  "$PY" - "$out" "$boundary" <<'PY'
import re
import sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
if not text.startswith("function hold\n"):
    print("invalid pointer boundary function")
    sys.exit(2)
lines = text.splitlines()
marker = "  Bl/" if sys.argv[2] == "call" else "  InlineAsm/"
where = next((i for i, line in enumerate(lines) if line.startswith(marker)), None)
if where is None:
    print("missing collector boundary")
    sys.exit(2)
before, after = "\n".join(lines[:where]), "\n".join(lines[where + 1:])
pattern = r"FMov/64f (d\d+), d0" if sys.argv[2] == "call" else r"FMovToFp/64 (d\d+),"
source = re.search(pattern, before)
store = re.search(r"StrFrame/64f (d\d+), (slot\d+\+0)", before)
if (not source or not store or source.group(1) != store.group(1)
        or not re.search(r"LdrFrame/64f \w+, " + re.escape(store.group(2)), after)
        or source.group(1) in {f"d{x}" for x in range(8, 16)}):
    print("possible pointer was not spilled across the collector boundary")
    sys.exit(1)
print("possible pointer spilled across collector boundary")
PY
}
check_fixed_pointer() {
  check_pointer_boundary "$1" pointer_fixed_asm call
}
check_asm_boundary() {
  check_pointer_boundary "$1" asm_collector_boundary asm
}

check_fixed_staging() {
  local drv=$1 prefix="$WORK/staged-pin" result
  [ -f "$WORK/expect.native_regalloc.fixed_staging.out" ] || return 2
  native_run "$drv" pin "$FIX_RA/fixed_staging.ir" "$prefix"
  result=$?
  [ "$result" -eq 0 ] || return 2
  cmp -s "$prefix.status" "$WORK/expect.native_regalloc.fixed_staging.status" || return 2
  if ! cmp -s "$prefix.out" "$WORK/expect.native_regalloc.fixed_staging.out"; then
    echo "staged physical operands were clobbered"
    return 1
  fi
  echo "staged physical operands retain both inputs"
}

check_dead_spills() {
  local ignored=$1 exe="$WORK/dead-spills-$RANDOM$EXE" result
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/dead_spills.iyi")" >"$WORK/dead-spills.log" 2>&1; then
    cat "$WORK/dead-spills.log"
    return 2
  fi
  result=$("$exe") || return 2
  case "$result" in
    0) echo "unused definitions have no spill stores"; return 0 ;;
    *[!0-9]*|'') echo "invalid dead-spill count"; return 2 ;;
    *) echo "unused definitions emitted $result spill stores"; return 1 ;;
  esac
}

check_odd_fpr_frame() {
  local ignored=$1 exe="$WORK/fpr-odd-$RANDOM$EXE" result
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/fpr_odd_frame.iyi")" >"$WORK/fpr-odd.log" 2>&1; then
    cat "$WORK/fpr-odd.log"
    return 2
  fi
  result=$("$exe") || return 2
  case "$result" in
    "16 1 1") echo "one saved FPR retains a 16-byte aligned frame"; return 0 ;;
    *[!0-9\ ]*|'') echo "invalid odd-FPR frame result"; return 2 ;;
    *) echo "odd-FPR frame is unaligned or lacks save/restore"; return 1 ;;
  esac
}

check_spill_weights() {
  local ignored=$1 exe="$WORK/spill-weights-$RANDOM$EXE" values
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_weights.iyi")" >"$WORK/spill-weights.log" 2>&1; then
    cat "$WORK/spill-weights.log"
    return 2
  fi
  if ! values=$("$exe"); then
    echo "spill weight fixture could not run"
    return 2
  fi
  "$PY" - "$values" <<'PY'
import sys
try:
    hot, cold, nested_hot, warm, cycle_hot, cycle_cold = map(int, sys.argv[1].split())
except ValueError:
    print("invalid spill weight fixture output")
    sys.exit(2)
if hot < 0 or cold != -1 or nested_hot < 0 or warm != -1 or cycle_hot < 0 or cycle_cold != -1:
    print("a hotter interval spilled instead of a colder one")
    sys.exit(1)
print("spill weights: hot and inner-loop values stay in registers")
PY
}

check_reload_carried() {
  local ignored=$1 exe="$WORK/reload-carried-$RANDOM$EXE" values
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/reload_carried.iyi")" >"$WORK/reload-carried.log" 2>&1; then
    cat "$WORK/reload-carried.log"
    return 2
  fi
  if ! values=$("$exe"); then
    echo "carried reload fixture could not run"
    return 2
  fi
  if [ "$values" != '0 1 1 2' ]; then
    echo "carried reloads: got $values, expected 0 1 1 2"
    return 1
  fi
}

check_reload_reuse() {
  local ignored=$1 exe="$WORK/reload-reuse-$RANDOM$EXE" values
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/reload_reuse.iyi")" >"$WORK/reload-reuse.log" 2>&1; then
    cat "$WORK/reload-reuse.log"
    return 2
  fi
  if ! values=$("$exe"); then
    echo "reload reuse fixture could not run"
    return 2
  fi
  "$PY" - "$values" <<'PY'
import sys
try:
    gpr_loads, defined, used, fpr_loads, copies_loads, reset_loads, asm_loads = map(int, sys.argv[1].split())
except ValueError:
    print("invalid reload reuse fixture output")
    sys.exit(2)
if (gpr_loads, fpr_loads, copies_loads, reset_loads, asm_loads) != (2, 2, 2, 1, 4) or defined != used:
    print("reload reuse or invalidation is incorrect")
    sys.exit(1)
print("reload reuse: GPR and FPR caches respect redefinitions and clobbers")
PY
}

# An exclusive loop is one instruction until the encoder expands it (CasLoop, RmwLoop), and the loaded word is written
# before the other operands are read again: each of its results must be a register apart from every operand (the status
# of the store is the encoder's own x16). The allocator keeps the inputs live through the definition; this reads every
# loop the selector emits for the atomic fixtures, after the reference and the linear allocator, from the driver's own
# MIR dump. Apple silicon runs a shared register without a fault often enough, so the hosted twins cannot see it.
check_exclusive_status() {
  local drv=$1
  [ -x "$drv" ] || return 2
  "$PY" - "$(native_path "$drv")" "$(native_path "$FIX_CG")" <<'PY'
import os
import re
import subprocess
import sys
from pathlib import Path

drv, directory = sys.argv[1:]
errors = []
defects = []
loops = 0
for name in ("atomics.ir", "rmw.ir", "narrow_cmpxchg.ir"):
    path = Path(directory) / name
    try:
        functions = re.findall(r"^define [^@\n]*@([^\s(]+)\(", path.read_text(encoding="utf-8"), re.M)
    except OSError as exc:
        errors.append(f"{name}: {exc}")
        continue
    for function in functions:
        for alloc in ("pin", "linear"):
            env = dict(os.environ, IYI_NATIVE_REGALLOC=alloc)
            try:
                result = subprocess.run([drv, "mir", str(path), function], env=env, capture_output=True, text=True)
            except OSError as exc:
                errors.append(f"{name} {function} {alloc}: {exc}")
                continue
            if result.returncode or not result.stdout.startswith("function " + function + "\n"):
                errors.append(f"{name} {function} {alloc}: invalid MIR: {result.stderr.strip()}")
                continue
            for line in result.stdout.splitlines():
                match = re.match(r"^  (CasLoop|RmwLoop)/\d+ (.*)$", line)
                if not match:
                    continue
                loops += 1
                results = 2 if match.group(1) == "CasLoop" else 1
                regs = [int(reg[1:]) for reg in re.findall(r"\b[xw]\d+\b", match.group(2))]
                if len(regs) != results + (3 if results == 2 else 2):
                    errors.append(f"{name} {function} {alloc}: unexpected operands: {line.strip()}")
                elif len(set(regs[:results])) != results or set(regs[:results]) & set(regs[results:]):
                    defects.append(f"{name} {function} {alloc}: {line.strip()}")
if loops < 20:
    errors.append(f"only {loops} exclusive loops were read")
for problem in errors:
    print("INVALID: " + problem)
for problem in defects:
    print("decisive: a result of the loop is also an operand: " + problem)
if errors:
    sys.exit(2)
if defects:
    sys.exit(1)
print(f"exclusive loops: {loops} read, each result apart from the operands")
PY
}

echo "== 5c. an exclusive loop's results are registers apart from its operands"
check_exclusive_status "$DRV" || fail "an exclusive loop writes a register it reads"

# Exercise literal motion, rematerialization, scratch-pool ordering, and scratch pinning.
check_mir_constants() {
  local exe expect out
  exe="$WORK/mir_constants$EXE"
  expect='hoist: hoisted=2 body_movimm=0 entry_movimm=4 entry_const=1
remat: body_movimm=1 imm_ok=true const_slot=-1 wide_slot=true frame_slots=8 entry_movimm=3
homes: 0 1 2 3 4 5 6 7 8 12 13 14 15 19
asm: 9 10 11 12 13 14 15
arg: hoisted=0 body_movimm=1
scratch: initial=-1 pinned=7 limited=2 x86_hoisted=0
x86: hoisted=1 entry_movimm=2 body_movimm=0 shared=true remat=true'
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/mir_constants.iyi")" >"$WORK/mir_constants.build.log" 2>&1; then
    cat "$WORK/mir_constants.build.log"
    return 2
  fi
  if ! out=$("$exe" 2>&1); then
    printf '%s\n' "$out"
    echo "mir constants fixture exited nonzero"
    return 1
  fi
  if [ "$out" != "$expect" ]; then
    printf 'expected:\n%s\ngot:\n%s\n' "$expect" "$out"
    return 1
  fi
  echo "mir constants: hoisting, rematerialization and target scratch pools match"
}
if check_mir_constants >"$WORK/mir_constants.pristine.log" 2>&1; then
  cat "$WORK/mir_constants.pristine.log"
else
  cat "$WORK/mir_constants.pristine.log"
  fail "MIR constants fixture"
fi

# The paired IR and hosted fixture checks runtime parity under both allocators. Here its MIR must also show the
# loop modulus built once in the preheader and at least one spilled constant rebuilt at a use.
check_const_pressure() {
  local drv=$1 out="$WORK/const_pressure.mir"
  [ -x "$drv" ] || return 2
  if ! "$drv" mir "$FIX_RA/const_pressure.ir" churn >"$out" 2>&1; then
    echo "could not emit the const pressure fixture"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import re
import sys
from pathlib import Path

blocks = {}
name = None
for line in Path(sys.argv[1]).read_text().splitlines():
    match = re.match(r"block \d+ (\S+)$", line)
    if match:
        name = match.group(1)
        blocks[name] = []
    elif name is not None:
        blocks[name].append(line)
if "entry" not in blocks or "body" not in blocks:
    print("const pressure: invalid MIR for churn")
    sys.exit(2)

def moves(block, imm=None):
    found = []
    for line in blocks[block]:
        match = re.match(r"\s+MovImm/64 (\S+) #imm=(-?\d+)$", line)
        if match and (imm is None or int(match.group(2)) == imm):
            found.append(match.group(1))
    return found

modulus = 1000000007
if len(moves("entry", modulus)) != 1:
    print("const pressure: the modulus is not built once in the preheader")
    sys.exit(1)
if moves("body", modulus):
    print("const pressure: the modulus is rebuilt inside the loop")
    sys.exit(1)
scratch = {"x9", "x10", "x11", "x12", "x13", "x14", "x15"}
if not any(reg in scratch for reg in moves("body")):
    print("const pressure: no spilled constant is rebuilt at a use inside the loop")
    sys.exit(1)
print("const pressure: the modulus is hoisted and spilled constants are rebuilt")
PY
}
if check_const_pressure "$DRV" >"$WORK/const_pressure.pristine.log" 2>&1; then
  cat "$WORK/const_pressure.pristine.log"
else
  cat "$WORK/const_pressure.pristine.log"
  fail "const pressure MIR"
fi
# The dead-call fixture: the trap's call sits inside each loop value's interval hull, but it never returns and no value
# is live after it. The loop values take caller-saved registers, so the function saves no callee-saved register and
# spills nothing. A save or a frame operation here means the hull decided the crossing, not liveness. In the second function
# a value is read for the last time ahead of a call every run makes, in the block of the call: it crosses nothing either.
check_dead_call_crossing() {
  local drv=$1 out="$WORK/dead_call_hull.mir"
  [ -x "$drv" ] || return 2
  if ! { "$drv" mir "$FIX_RA/dead_call_hull.ir" sum_to && "$drv" mir "$FIX_RA/dead_call_hull.ir" read_ahead; } >"$out" 2>&1; then
    echo "could not emit the dead-call fixture"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()
if not text.startswith("function sum_to\n") or "\nfunction read_ahead\n" not in text:
    print("invalid MIR for the dead-call fixture")
    sys.exit(2)
bad = re.findall(r"^  (?:SpStore|SpLoad|Stp|Ldp|StrFrame|LdrFrame)/", text, re.M)
if bad:
    print(f"a value crosses a call it is not read behind: {len(bad)} callee-saved or frame operation(s)")
    sys.exit(1)
print("dead call crossing: values nothing reads behind the call use caller-saved registers, with no save and no frame slot")
PY
}
if check_dead_call_crossing "$DRV" >"$WORK/dead_call.pristine.log" 2>&1; then
  cat "$WORK/dead_call.pristine.log"
else
  cat "$WORK/dead_call.pristine.log"
  fail "dead-call crossing MIR fixture"
fi
# A callee-saved register that would go in no pair: the value is saved around the one call of a run, and the register keeps what it
# held for the caller. Where the saves would be more, or two registers go in a pair, they are taken as ever.
check_lone_save() {
  local drv=$1 out="$WORK/lone_save.txt" name
  [ -x "$drv" ] || return 2
  : >"$out"
  for name in keeps_one crosses_two keeps_two in_a_loop; do
    if ! "$drv" mir "$FIX_RA/lone_save.ir" "$name" >"$WORK/lone_save.mir" 2>&1; then
      echo "could not emit the lone-register fixture"
      return 2
    fi
    echo "$name $(grep -Ec '^  (StrFrame|LdrFrame)/64 x' "$WORK/lone_save.mir") $(grep -Ec '^  (SpStore|SpLoad|Stp|Ldp)/64 x(19|2[0-8])' "$WORK/lone_save.mir")" >>"$out"
  done
  if [ "$(cat "$out")" != "keeps_one 2 0
crosses_two 0 2
keeps_two 0 2
in_a_loop 0 2" ]; then
    echo "a lone callee-saved register (function, saves around calls, saves at the entry and exit):"
    cat "$out"
    return 1
  fi
  echo "lone register: a value across the one call of a run is saved around it, and the caller's register is left alone"
}
if check_lone_save "$DRV" >"$WORK/lone_save.pristine.log" 2>&1; then
  cat "$WORK/lone_save.pristine.log"
else
  cat "$WORK/lone_save.pristine.log"
  fail "lone callee-saved register MIR fixture"
fi
# A loop reads eight values on every turn, and a way it seldom takes holds nine more in a loop of its own. The eight are stored ahead
# of that way and read again behind it, and have registers elsewhere. One the way changes, or a way that is left from its middle, is
# not set aside so.
check_set_aside() {
  local drv=$1 out="$WORK/set_aside.txt" name
  [ -x "$drv" ] || return 2
  : >"$out"
  for name in set_aside set_aside_changed set_aside_leave; do
    if ! "$drv" mir "$FIX_RA/$name.ir" walk >"$WORK/set_aside.mir" 2>&1; then
      echo "could not emit the set-aside fixture"
      return 2
    fi
    echo "$name $(grep -c 'slot' "$WORK/set_aside.mir")" >>"$out"
  done
  if [ "$(cat "$out")" != "set_aside 23
set_aside_changed 29
set_aside_leave 52" ]; then
    echo "values set aside on a rare way (function, loads and stores of the frame in it):"
    cat "$out"
    return 1
  fi
  echo "set aside: what a loop reads on every turn lies in the frame on the way it seldom takes, and is not written there elsewhere"
}
if check_set_aside "$DRV" >"$WORK/set_aside.pristine.log" 2>&1; then
  cat "$WORK/set_aside.pristine.log"
else
  cat "$WORK/set_aside.pristine.log"
  fail "set-aside MIR fixture"
fi

# R10 copy renaming: a copy whose source dies where the destination is not live merges; the copy whose source is
# redefined while the destination is still read stays. The fixture prints the merge count and the moves it leaves.
check_copy_rename() {
  local ignored=$1 exe="$WORK/copy-rename-$RANDOM$EXE" out="$WORK/copy-rename.out"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/copy_rename.iyi")" >"$WORK/copy-rename.log" 2>&1; then
    cat "$WORK/copy-rename.log"
    return 2
  fi
  if ! "$exe" >"$out" 2>&1; then
    echo "copy renaming fixture could not run"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text().splitlines()
if not lines or lines[0] != "merged 1":
    print("copy renaming: expected exactly one merge, got " + (lines[0] if lines else "nothing"))
    sys.exit(1)
moves = [line for line in lines if line.startswith("  Mov/64")]
if len(moves) != 1:
    print(f"copy renaming: {len(moves)} moves remain, expected only the copy that shares a live range")
    sys.exit(1)
print("copy renaming: a copy whose source dies merges; the copy whose source is redefined stays")
PY
}

# A copy on a way seldom taken, between a value that lives across a call and one that lives across none, is left as it is.
check_copy_rare() {
  local ignored=$1 exe="$WORK/copy-rare-$RANDOM$EXE" out="$WORK/copy-rare.out"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/copy_rare.iyi")" >"$WORK/copy-rare.log" 2>&1; then
    cat "$WORK/copy-rare.log"
    return 2
  fi
  if ! "$exe" >"$out" 2>&1; then
    echo "rare copy fixture could not run"
    return 2
  fi
  if [ "$(tr -d '\r' <"$out")" != "rare 0
every run 1" ]; then
    echo "copies merged (on a way seldom taken, on a way every run takes):"
    cat "$out"
    return 1
  fi
  echo "rare copy: left on its way, merged where every run makes it"
}

# R10 spilled copies and dead spill stores: a copy between a spilled value and a fixed register is one load or store, a
# copy into an unread spilled value is dropped, and a store to a slot that no reload reads is removed.
check_spill_copies() {
  local ignored=$1 exe="$WORK/spill-copies-$RANDOM$EXE" out="$WORK/spill-copies.out"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/spill_copies.iyi")" >"$WORK/spill-copies.log" 2>&1; then
    cat "$WORK/spill-copies.log"
    return 2
  fi
  if ! "$exe" >"$out" 2>&1; then
    echo "spilled copy fixture could not run"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text().splitlines()
if not lines or lines[0] != "function spilled":
    print("invalid MIR for the spilled-copy fixture")
    sys.exit(2)
if any(line.startswith("  Mov/") for line in lines):
    print("spilled copies: a copy still goes through a scratch register")
    sys.exit(1)
for need in ("  LdrFrame/64 x1, slot0+0", "  StrFrame/64 x0, slot1+0", "  LdrFrame/64 x0, slot1+0"):
    if need not in lines:
        print("spilled copies: expected " + need.strip())
        sys.exit(1)
stores = [line for line in lines if line.startswith("  StrFrame/")]
if len(stores) != 2 or any("slot3" in line or "slot4" in line for line in stores):
    print(f"dead spill stores: {len(stores)} stores remain, expected only the two that are reloaded")
    sys.exit(1)
if any(" x2" in line for line in lines):
    print("spilled copies: the dead copy into an unread value still reaches the dump")
    sys.exit(1)
print("spilled copies: each copy to or from a fixed register is one load or store; dead stores are gone")
PY
}

# R10 stale copy: a spilled value redefined by a store from a fixed register is reloaded at its next read, because the
# scratch register that held its old value no longer serves it. Without the reload nothing reads the slot, and the
# dead-store pass then removes both stores, so a missing store is the same failure.
check_stale_copy() {
  local ignored=$1 exe="$WORK/stale-copy-$RANDOM$EXE" out="$WORK/stale-copy.out"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/stale_copy.iyi")" >"$WORK/stale-copy.log" 2>&1; then
    cat "$WORK/stale-copy.log"
    return 2
  fi
  if ! "$exe" >"$out" 2>&1; then
    echo "stale copy fixture could not run"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text().splitlines()
if not lines or lines[0] != "function stale" or not any(line.startswith("  AddImm/64 ") and line.endswith("#imm=2") for line in lines):
    print("invalid MIR for the stale-copy fixture")
    sys.exit(2)
store = "  StrFrame/64 x0, slot0+0"
if store not in lines:
    print("stale copy: the store from x0 is gone, so no later read reloads the value it defined")
    sys.exit(1)
after = lines[lines.index(store) + 1:]
if not any(line.startswith("  LdrFrame/64 ") and line.endswith(", slot0+0") for line in after):
    print("stale copy: the read after the store from x0 takes the scratch register's old value")
    sys.exit(1)
print("stale copy: a value redefined from a fixed register is reloaded at its next read")
PY
}

# A fixed operand in a spill scratch register (x10) stays out of scratch allocation from its staging to its use. The
# copies around inline assembly are single loads now, so fixed_staging.ir no longer puts a scratch reload between the
# two; this fixture does, with MIR written by hand.
check_staged_scratch() {
  local ignored=$1 exe="$WORK/staged-scratch-$RANDOM$EXE" out="$WORK/staged-scratch.out"
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/staged_scratch.iyi")" >"$WORK/staged-scratch.log" 2>&1; then
    cat "$WORK/staged-scratch.log"
    return 2
  fi
  if ! "$exe" >"$out" 2>&1; then
    echo "staged scratch fixture could not run"
    return 2
  fi
  "$PY" - "$out" <<'PY'
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text().splitlines()
staging, use = "  LdrFrame/64 x10, slot1+0", "  StrFrame/64 x10, slot3+0"
if not lines or lines[0] != "function staged" or staging not in lines or use not in lines:
    print("invalid MIR for the staged-scratch fixture")
    sys.exit(2)
first, last = lines.index(staging), lines.index(use)
if first >= last or not any(line.startswith("  LdrFrame/64 ") and line.endswith(", slot0+0") for line in lines[first + 1:last]):
    print("invalid MIR for the staged-scratch fixture: no reload sits between the staging and the use")
    sys.exit(2)
for line in lines[first + 1:last]:
    if line.split()[1].rstrip(",") == "x10" and not line.startswith("  StrFrame/"):
        print("staged scratch: a reload took the fixed operand's register: " + line.strip())
        sys.exit(1)
print("staged scratch: a fixed operand in a scratch register survives a reload between its staging and its use")
PY
}
if check_copy_rename "$DRV" >"$WORK/copy_rename.pristine.log" 2>&1; then
  cat "$WORK/copy_rename.pristine.log"
else
  cat "$WORK/copy_rename.pristine.log"
  fail "copy renaming fixture"
fi

if check_copy_rare "$DRV" >"$WORK/copy_rare.pristine.log" 2>&1; then
  cat "$WORK/copy_rare.pristine.log"
else
  cat "$WORK/copy_rare.pristine.log"
  fail "rare copy MIR fixture"
fi
if check_spill_copies "$DRV" >"$WORK/spill_copies.pristine.log" 2>&1; then
  cat "$WORK/spill_copies.pristine.log"
else
  cat "$WORK/spill_copies.pristine.log"
  fail "spilled copy and dead store fixture"
fi
if check_stale_copy "$DRV" >"$WORK/stale_copy.pristine.log" 2>&1; then
  cat "$WORK/stale_copy.pristine.log"
else
  cat "$WORK/stale_copy.pristine.log"
  fail "stale scratch copy fixture"
fi
if check_staged_scratch "$DRV" >"$WORK/staged_scratch.pristine.log" 2>&1; then
  cat "$WORK/staged_scratch.pristine.log"
else
  cat "$WORK/staged_scratch.pristine.log"
  fail "staged scratch fixture"
fi
# A hoisted rematerializable constant that the linear allocator gives a register keeps its definition in the preheader:
# only a spilled one is rebuilt at each use.
check_remat_home() {
  local ignored=$1 exe="$WORK/remat-home-$RANDOM$EXE" out="$WORK/remat-home.out" first
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/remat_home.iyi")" >"$WORK/remat-home.log" 2>&1; then
    cat "$WORK/remat-home.log"
    return 2
  fi
  if ! "$exe" >"$out" 2>&1; then
    echo "rematerialized home fixture could not run"
    return 2
  fi
  first=$(head -n 1 "$out")
  case "$first" in
    "remat_home: hoisted=1 remat=true home=true preheader_defs=1")
      echo "rematerialized home: a hoisted constant with a register keeps its one definition in the preheader" ;;
    "remat_home: hoisted=1 remat=true home=true preheader_defs="*)
      cat "$out"
      echo "rematerialized home: the preheader does not define the constant's register once"
      return 1 ;;
    *)
      cat "$out"
      echo "invalid setup for the rematerialized home fixture"
      return 2 ;;
  esac
}
if check_remat_home "$DRV" >"$WORK/remat_home.pristine.log" 2>&1; then
  cat "$WORK/remat_home.pristine.log"
else
  cat "$WORK/remat_home.pristine.log"
  fail "rematerialized home fixture"
fi
# Which numbers x86_64 makes again where they are read: one written once, in all 64 bits or small and not negative.
check_numbers_again() {
  local ignored=$1 exe="$WORK/numbers-again-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/numbers_again.iyi")" >"$WORK/numbers-again.log" 2>&1; then
    cat "$WORK/numbers-again.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "numbers: spilled=4 wide=true twice=false negative=false small=true" ]; then
    echo "a number written twice, or one whose upper bits another instruction would fill, is made again, or a plain one is not: $line"
    return 1
  fi
  echo "numbers again: a number written once is made again where it is read; one written twice and a negative 32-bit one are kept"
}
if check_numbers_again "$DRV" >"$WORK/numbers_again.pristine.log" 2>&1; then
  cat "$WORK/numbers_again.pristine.log"
else
  cat "$WORK/numbers_again.pristine.log"
  fail "numbers again fixture"
fi
# What a branch's target reads is kept by the clean-up behind allocation, though its block writes the register again.
check_peephole_branch() {
  local ignored=$1 exe="$WORK/peephole-branch-$RANDOM$EXE" line
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/peephole_branch.iyi")" >"$WORK/peephole-branch.log" 2>&1; then
    cat "$WORK/peephole-branch.log"
    return 2
  fi
  line=$("$exe" 2>&1)
  if [ "$line" != "peephole_branch: one=1 across=1 moved=1 address=1" ]; then
    echo "a value only a branch's target reads was dropped or moved, its block writing the register behind the branch: $line"
    return 1
  fi
  echo "peephole: a value read where a branch goes stays, in its block, in one ahead of it, behind a copy and as an address"
}
if check_peephole_branch "$DRV" >"$WORK/peephole_branch.pristine.log" 2>&1; then
  cat "$WORK/peephole_branch.pristine.log"
else
  cat "$WORK/peephole_branch.pristine.log"
  fail "peephole branch fixture"
fi
# Asm inputs in callee-saved registers the constraints name, on AArch64, System V and Win64, under both allocators: no
# value's home is a register an instruction names, and the frame saves every callee-saved register the function writes.
check_named_regs() {
  local ignored=$1 exe="$WORK/named-regs-$RANDOM$EXE" values expected
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/named_regs.iyi")" >"$WORK/named-regs.log" 2>&1; then
    cat "$WORK/named-regs.log"
    return 2
  fi
  values=$("$exe") || return 2
  expected=$(printf '%s\n' aarch64 sysv win64 | while read -r conv; do echo "$conv pin homes_clear=1 saved=1 linear homes_clear=1 saved=1"; done)
  if [ "$values" != "$expected" ]; then
    printf 'named registers: a home in a named register, or a written callee-saved register not saved:\n%s\n' "$values"
    return 1
  fi
  echo "named registers: no home in a register an asm input is staged into, and every staged callee-saved register is saved"
}
if check_named_regs "$DRV" >"$WORK/named_regs.pristine.log" 2>&1; then
  cat "$WORK/named_regs.pristine.log"
else
  cat "$WORK/named_regs.pristine.log"
  fail "named register fixture"
fi
check_cross_target() {
  local ignored=$1 exe="$WORK/cross-target-$RANDOM$EXE" values expected
  if ! ./bin/iyi build -o "$(native_path "$exe")" "$(native_path "$FIX_RA/cross_target.iyi")" >"$WORK/cross-target.log" 2>&1; then
    cat "$WORK/cross-target.log"
    return 2
  fi
  values=$("$exe") || return 2
  expected=$(printf 'constraints 0 0 0\ntied 0 0\nsysv 2 2 1 3 3 2\nwin64 2 2 1 3 3 2')
  if [ "$values" != "$expected" ]; then
    printf 'cross-target allocator invariants failed:\n%s\n' "$values"
    return 1
  fi
  echo "cross-target: early-clobber and tied operands stay distinct; rsp and rbp use the normal spill path"
}
if ! check_cross_target "$DRV" >"$WORK/cross_target.pristine.log" 2>&1; then
  cat "$WORK/cross_target.pristine.log"
  fail "cross-target allocator invariants"
else
  cat "$WORK/cross_target.pristine.log"
fi


echo "== 6. mutation proofs"
prove_mutation "short branches: a rel8 one byte past its reach" \
  src/compiler/native/amd64/encode_fn.iyi check_short_branch \
  'delta > 127_i64) # short-branch-reach' \
  'delta > 128_i64) # short-branch-reach'
prove_mutation "write-through: leave a carried float in its slot" \
  src/compiler/native/regalloc_linear.iyi check_loop_float_cross \
  '    write_through
    keep_in_loops' \
  '    write_through if false
    keep_in_loops'
prove_mutation "write-through: no store behind a write" \
  src/compiler/native/regalloc_linear.iyi check_loop_float_cross \
  'if op.kind == OperandKind::Virtual && @through[op.reg] # through-store' \
  'if false && op.kind == OperandKind::Virtual && @through[op.reg] # through-store'
prove_mutation "liveness: retain merged source columns" \
  src/compiler/native/regalloc_linear.iyi check_liveness_mutant \
  '      bit_set(stale, v) # liveness-clear-merged-source' \
  '      bit_set(stale, v) if false # liveness-clear-merged-source'
prove_mutation "liveness: propagate through a definition" \
  src/compiler/native/regalloc_linear.iyi check_liveness_mutant \
  '          if !bit_in?(written, p * row, s) && !bit?(@live_in[p], v)                         # liveness-kill-edge' \
  '          if !bit?(@live_in[p], v)                                                          # liveness-kill-edge'
prove_mutation "liveness: carry rows after a fall-through edge changes" \
  src/compiler/native/regalloc_linear.iyi check_liveness_graph_change \
  '  return {merged, nil} if graph_changed' \
  '  return {merged, nil} if false && graph_changed'
prove_mutation "liveness solver: do not revisit a changed successor" \
  src/compiler/native/regalloc_linear.iyi check_liveness_successor \
  '          revisit = true if s >= 0 && s < nb && modified[s] > evaluated[b]' \
  '          revisit = true if false && s >= 0 && s < nb && modified[s] > evaluated[b]'
prove_mutation "liveness solver: do not revisit a changed self-edge" \
  src/compiler/native/regalloc_linear.iyi check_liveness_self_edge \
  '          revisit = true if s >= 0 && s < nb && modified[s] > evaluated[b]' \
  '          revisit = true if s >= 0 && s < nb && s != b && modified[s] > evaluated[b]'
prove_mutation "floating ABI: flag typed parameters and call results" \
  src/compiler/native/regalloc_linear.iyi check_typed_abi_fprs \
  '                if @fn.vreg_classes[v] == RegClass::Fpr && is_role?(@fn.isa, inst, Role::Copy) && src.reg >= 32 && src.reg < 64 && (typed_fixed & (1_u64 << src.reg)) != 0_u64 # typed-fixed-fpr' \
  '                if false && @fn.vreg_classes[v] == RegClass::Fpr && is_role?(@fn.isa, inst, Role::Copy) && src.reg >= 32 && src.reg < 64 && (typed_fixed & (1_u64 << src.reg)) != 0_u64 # typed-fixed-fpr'
prove_mutation "floating arithmetic: flag numeric results as possible pointers" \
  src/compiler/native/target.iyi check_typed_fpr_provenance \
  '    return op == MOp::FAdd || op == MOp::FSub || op == MOp::FMul || op == MOp::FDiv ||' \
  '    return false if op == MOp::FAdd
    return op == MOp::FAdd || op == MOp::FSub || op == MOp::FMul || op == MOp::FDiv ||'
prove_mutation "collector: lose pointer provenance through integer selects" \
  src/compiler/native/regalloc_linear.iyi check_typed_fpr_provenance \
  '          gpr_bits = @fn.vreg_classes[v] == RegClass::Gpr && bitwise_gpr_value?(@fn.isa, inst)' \
  '          gpr_bits = false' \
  '          elsif !unknown && ((@fn.vreg_classes[v] == RegClass::Fpr && typed_fpr_value?(@fn.isa, inst)) || integer_literal?(@fn.isa, inst))' \
  '          elsif !unknown && ((@fn.vreg_classes[v] == RegClass::Fpr && typed_fpr_value?(@fn.isa, inst)) || @fn.vreg_classes[v] == RegClass::Gpr)'
prove_mutation "floating load: flag typed memory values as possible pointers" \
  src/compiler/native/target.iyi check_typed_float_load \
  '    return true if op == MOp::Ldr || op == MOp::LdrFrame # typed-fpr-load' \
  '    return false if op == MOp::Ldr || op == MOp::LdrFrame # typed-fpr-load'
prove_mutation "reload carried: no block takes what the one before it holds" \
  src/compiler/native/regalloc_linear.iyi check_reload_carried \
  'from[b] >= 0 && from[b] < b ? held[from[b]].dup : int_row(64, -1), scratch, fp_scratch) # reload-carried' \
  'int_row(64, -1), scratch, fp_scratch) # reload-carried'
prove_mutation "reload carried: a value read behind the first branch is held on that branch's way too" \
  src/compiler/native/regalloc_linear.iyi check_reload_carried \
  '    cache.each_with_index { |v, r| cache[r] = -1 if out[r] != v } # reload-every-way' \
  '    cache.each_with_index { |v, r| cache[r] = v if out[r] != v } # reload-every-way'
prove_mutation "reload carried: a register is kept for a value the reader takes from the frame" \
  src/compiler/native/regalloc_linear.iyi check_reload_carried \
  'if reader && reads_frame?(fn.isa, reader, v) # reload-frame-operand' \
  'if reader && false # reload-frame-operand'
prove_mutation "reload carried: a block entered from two takes what the last of them holds" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  'entered[s] == 1 ? b : -1 # reload-sole-way' \
  'b # reload-sole-way'
prove_mutation "reload carried: a register keeps the old value of a copy that shares its source's slot" \
  src/compiler/native/regalloc_linear.iyi check_reload_carried \
  '          cache.each_with_index { |v, r| cache[r] = -1 if v == d.reg } if same_slot && d.reg != s.reg # shared-slot-forgets' \
  '          nil # shared-slot-forgets'
prove_mutation "reload reuse: retain GPR scratch across inline asm" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  '      gprs.each { |r| cache[r] = -1 } # asm-clears-scratch-cache' \
  '      gprs.each { |r| cache[r] = cache[r] } # asm-clears-scratch-cache'
prove_mutation "reload reuse: retain FPR scratch across inline asm" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  '      fprs.each { |r| cache[r] = -1 }' \
  '      fprs.each { |r| cache[r] = cache[r] }'
prove_mutation "collector: trust an unknown fixed FPR source" \
  src/compiler/native/regalloc_linear.iyi check_fixed_pointer \
  '                unknown = true # fixed-fpr-provenance-unknown' \
  '                safe_roots << v # fixed-fpr-provenance-unknown'
prove_mutation "collector: ignore inline asm as a collector boundary" \
  src/compiler/native/regalloc_linear.iyi check_asm_boundary \
  '        if inst.call || !(inst.asm.nil? || inst.asm.as(AsmBody).quiet) # collector-boundary' \
  '        if inst.call # collector-boundary'
prove_mutation "spill: a definition that nothing reads keeps its spill store" \
  src/compiler/native/regalloc_linear.iyi check_dead_spills \
  '  drop_dead_spill_stores(fn)' \
  '  nil'
prove_mutation "floating-point frame: remove one matched d9 save and restore" \
  src/compiler/native/frame.iyi check_fpr_frame \
  '  offset = round_up(f.outgoing_bytes, 8_i64)' \
  '  f.callee_saved = f.callee_saved.reject { |reg| reg == 41 }
  offset = round_up(f.outgoing_bytes, 8_i64)'
prove_mutation "floating-point frame: restore FPRs from the wrong offsets" \
  src/compiler/native/frame.iyi check_fpr_frame \
  '  f = fn.frame
  acc = [] of MInst
  block.insts.each do |inst|' \
  '  f = fn.frame
  f.saves_offset = f.saves_offset + 8_i64
  acc = [] of MInst
  block.insts.each do |inst|'
prove_mutation "floating-point frame: omit alignment for an odd save" \
  src/compiler/native/frame.iyi check_odd_fpr_frame \
  '  f.frame_size = round_up(offset, stack_align)' \
  '  f.frame_size = offset'
if [ "$HOST_ID" = darwin-arm64 ]; then
  prove_mutation "asm: do not save the caller's x19 before a callee clobbers it" \
    src/compiler/native/frame.iyi check_asm_callee_saved \
    '          acc << pair
          i = i + 2
          next
        end
      end
      acc << save_inst(fn, i)' \
    '          acc << pair unless fn.name == "clobbered" && (f.callee_saved[i] == 19 || f.callee_saved[i + 1] == 19)
          i = i + 2
          next
        end
      end
      acc << save_inst(fn, i) unless fn.name == "clobbered" && f.callee_saved[i] == 19'
else
  host_limited "runtime mutation: asm callee-saved registers (macOS arm64)"
fi
prove_mutation "spill reload: overwrite a staged physical operand" \
  src/compiler/native/regalloc_linear.iyi check_staged_scratch \
  '    blocked = fixed[index] # protect-staged-physical' \
  '    blocked = 0_u64 # protect-staged-physical'
prove_mutation "reload reuse: reload each use instead of reusing a scratch register" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  '    return r if cache[r] == v && (blocked & mask) == 0_u64' \
  '    return r if false && cache[r] == v && (blocked & mask) == 0_u64'
prove_mutation "reload reuse: ignore explicit physical definitions" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  '        cache[op.reg] = -1 # physical-def-invalidates-reload' \
  '        cache[op.reg] = cache[op.reg] # physical-def-invalidates-reload'
prove_mutation "reload reuse: ignore call clobbers" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  '      cache[reg] = -1 if reg >= 0 && reg < 64 # call-clobber-invalidates-reload' \
  '      cache[reg] = cache[reg] if reg >= 0 && reg < 64 # call-clobber-invalidates-reload'
prove_mutation "reload reuse: discard unrelated cached values after a redefinition" \
  src/compiler/native/regalloc_linear.iyi check_reload_reuse \
  '          cache[r] = -1 if r != reg && cache[r] == v' \
  '          cache[r] = -1 if r != reg'
prove_mutation "spill weights: the values take registers in the order they were made" \
  src/compiler/native/regalloc_linear.iyi check_spill_weights \
  '        keys[v] = density(v)' \
  '        keys[v] = 0_i64'
prove_mutation "spill weights: discard nesting depth" \
  src/compiler/native/regalloc_linear.iyi check_spill_weights \
  '    depth[v] = (owner[v] >= 0 ? depth[owner[v]] : 0) + (header[v] ? 1 : 0)' \
  '    depth[v] = header[v] || owner[v] >= 0 ? 1 : 0'
prove_mutation "spill weights: mistake irreducible edges for natural backedges" \
  src/compiler/native/regalloc_linear.iyi check_spill_weights \
  '      if dfs_ancestor?(number, last, s, b) && dfs_ancestor?(dom[0], dom[1], s, b)' \
  '      if dfs_ancestor?(number, last, s, b)'
prove_mutation "assignment: a register is given to two values that are live together" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      return false if span_taken?(row, @seg_lo[k], @seg_hi[k])' \
  '      nil'
prove_mutation "eviction: a value takes a register an instruction wants for itself meanwhile" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      next unless free_in?(@fixed[reg], v) # evict-fixed' \
  '      nil # evict-fixed'
prove_mutation "eviction: a holder of the register that lives at the same time stays in it" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      @homes[u] = -1
      @saver[u] = false' \
  '      @saver[u] = false'
prove_mutation "loop register: a read behind a lost register is not loaded again" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '            @scan.loop_loads << LoopLoad.new(v, r, b, i) if write # loop-reload-before-read' \
  '            nil # loop-reload-before-read'
prove_mutation "loop register: a branch to a block that expects the value loads nothing" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      if !valid && what & split_exits != 0 && wanted_beyond?(b, insts[i]) # loop-load-at-exit' \
  '      if false # loop-load-at-exit'
prove_mutation "loop register: a block that falls into one that expects the value loads nothing" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      @scan.loop_loads << LoopLoad.new(v, r, b, insts.size) if write # loop-load-at-end' \
  '      nil # loop-load-at-end'
prove_mutation "loop register: a call does not take the register" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      valid = false if held_at_read || clobbers?(b, e, r) # loop-register-lost' \
  '      valid = false if held_at_read # loop-register-lost'
prove_mutation "loop register: another value that had the register in between left the value there" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      valid = false if valid && taken?(row, position, p - 1) # loop-register-between' \
  '      nil # loop-register-between'
prove_mutation "loop register: nothing is loaded ahead of the loop" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '        @scan.loop_loads << LoopLoad.new(v, r, entry, entry_index(entry)) if write # loop-entry-load' \
  '        nil # loop-entry-load'
prove_mutation "loop register: the block ahead of the loop may go elsewhere" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      if found >= 0 || @scan.succs[b].size != 1 || !leaves_at_end?(b) # loop-entry-alone' \
  '      if found >= 0 # loop-entry-alone'
prove_mutation "loop register: the load is in one of the blocks that enter the loop" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '      if found >= 0 || @scan.succs[b].size != 1 || !leaves_at_end?(b) # loop-entry-alone' \
  '      if @scan.succs[b].size != 1 || !leaves_at_end?(b) # loop-entry-alone'
prove_mutation "loop register: a write to the register does not reach the slot" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '        through << slot_access(fn, false, kept, op.reg)                     # loop-write-slot' \
  '        nil                                                                 # loop-write-slot'
prove_mutation "loop register: a scratch register keeps the value from before a write to the register of a loop" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '        cache.each_with_index { |held, c| cache[c] = -1 if held == op.reg } # loop-write-forgets' \
  '        nil # loop-write-forgets'
prove_mutation "loop register: a result goes to a register another value is given there" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '    return false if held_at_write || what & (split_calls | split_asm) != 0' \
  '    return false if what & (split_calls | split_asm) != 0'
prove_mutation "loop register: a sum goes to the register its operand did not come from" \
  src/compiler/native/regalloc_linear.iyi check_allocation_walk \
  '    what & split_reads == 0 || read # loop-write-through' \
  '    true # loop-write-through'
prove_mutation "linear: liveness drops the fall-through successor" \
  src/compiler/native/regalloc_linear.iyi check_fallthrough_liveness \
  '  if falls && b + 1 < fn.blocks.size' \
  '  if false && falls && b + 1 < fn.blocks.size'
prove_mutation "intervals: a value live into a block laid out before its definition starts at the block's end" \
  src/compiler/native/regalloc_linear.iyi check_live_row_bits \
  '        close_segment(v, first, open_end[v])' \
  '        nil'
prove_mutation "intervals: the row walk drops bit 63 of every word" \
  src/compiler/native/regalloc_linear.iyi check_live_row_bits \
  '      word = row[w]' \
  '      word = row[w] & 9223372036854775807_u64'
prove_mutation "linear slots: keep uses live through every definition (more spills than the table allows)" \
  src/compiler/native/regalloc_linear.iyi check_slot_mutant \
  '        use_end = distinct_inputs_and_defs?(@fn.isa, inst) ? pos + 1 : pos' \
  '        use_end = pos + 1'
prove_mutation "intervals: the row walk numbers a later word's registers wrongly (the spill table rejects it)" \
  src/compiler/native/regalloc_linear.iyi check_slot_mutant \
  '      v = w << 6' \
  '      v = w << 5'
prove_mutation "floating-point frame: omit callee-saved FPR stores" \
  src/compiler/native/frame.iyi check_fpr_frame \
  '  while i < f.callee_saved.size
    if wrap[i] == 0' \
  '  while i < f.callee_saved.size
    if fpr_id?(f.callee_saved[i])
      i = i + 1
      next
    end
    if wrap[i] == 0'
prove_mutation "floating-point frame: omit the FPR restore on the early return" \
  src/compiler/native/frame.iyi check_fpr_frame \
  '              acc << pair
              i = i + 2' \
  '              acc << pair unless fpr_id?(f.callee_saved[i]) && block.name == "negative"
              i = i + 2' \
  '          acc << m
        end
        i = i + 1' \
  '          acc << m unless m.fp && block.name == "negative"
        end
        i = i + 1'
prove_mutation "floating-point frame: omit callee-saved FPR restores" \
  src/compiler/native/frame.iyi check_fpr_frame \
  '              acc << pair
              i = i + 2' \
  '              acc << pair unless fpr_id?(f.callee_saved[i]) || fpr_id?(f.callee_saved[i + 1])
              i = i + 2' \
  '          acc << m
        end
        i = i + 1' \
  '          acc << m unless fpr_id?(f.callee_saved[i])
        end
        i = i + 1'
prove_mutation "coalescing: ignore virtual-register copy hints" \
  src/compiler/native/regalloc_linear.iyi check_copy_hint \
  '      reg = @hint_is_reg[k] ? @hint_to[k] : @homes[@hint_to[k]]' \
  '      reg = @hint_is_reg[k] ? @hint_to[k] : -1'
prove_mutation "coalescing: merge a general value with a floating-point one" \
  src/compiler/native/regalloc_linear.iyi check_copy_class \
  '      next unless fn.vreg_classes[d] == fn.vreg_classes[s] # a copy within one register file, floating-point ones too' \
  '      nil'
prove_mutation "coalescing: a destination redefined while its source lives is merged with it" \
  src/compiler/native/regalloc_linear.iyi check_copy_redefined \
  '        conflict[d_k] = true if d_k >= 0 && !own && bit?(live, cand_src[d_k])' \
  '        conflict[d_k] = false if d_k >= 0 && !own && bit?(live, cand_src[d_k])'
prove_mutation "caller-saved crossing: the values a call crosses in caller-saved registers are not saved" \
  src/compiler/native/regalloc_linear.iyi check_caller_saved_cross \
  '  scan.insert_call_saves
' '  nil
'
prove_mutation "redundant spill stores: a register written after its load still holds the slot" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_redundant \
  $'          r = register_of(fn, op)\n          written = written | (1_u64 << r) if r >= 0 && r < 64\n' \
  $'          r = register_of(fn, op)\n          nil\n'
prove_mutation "redundant spill stores: a call leaves the registers holding their slots" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_redundant \
  '        if inst.call || !inst.asm.nil?
          held.each { |s| holders[s] = 0_u64 }' \
  '        if false
          held.each { |s| holders[s] = 0_u64 }'
prove_mutation "redundant spill stores: a store to the slot leaves the other registers holding it" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_redundant \
  '            holders[slot] = 1_u64 << r
' \
  '            holders[slot] = holders[slot] | (1_u64 << r)
'
prove_mutation "redundant spill stores: a load of another slot keeps the register's first slot" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_redundant \
  '          forget_registers(holders, held, bit) if (known & bit) != 0_u64
' ''
prove_mutation "16-byte values: a spill slot of 8 bytes" \
  src/compiler/native/regalloc_linear.iyi check_wide_spill \
  '  fn.vreg_wide[v] ? 16_i64 : 8_i64 # wide-spill-slot' \
  '  8_i64 # wide-spill-slot'
prove_mutation "16-byte values: a spill moves the low half" \
  src/compiler/native/regalloc_linear.iyi check_wide_spill \
  '  m.size = fn.vreg_wide[v] ? 128 : 64 # wide-spill-access' \
  '  m.size = 64 # wide-spill-access'
prove_mutation "16-byte values: placed among the others by their weight" \
  src/compiler/native/regalloc_linear.iyi check_wide_spill \
  '    return 9223372036854775807_i64 if @fn.vreg_wide[v]' \
  '    nil'
prove_mutation "redundant spill stores: a copy of a register does not hold its slots" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_redundant \
  '          held.each { |s| holders[s] = holders[s] | bit if (holders[s] & from) != 0_u64 } # copy-holds-slot' \
  '          nil # copy-holds-slot'
prove_mutation "redundant spill stores: a register that takes a copy holds its old slots too" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_redundant \
  '          forget_registers(holders, held, bit) if (known & bit) != 0_u64                  # copy-forgets-slots' \
  '          nil # copy-forgets-slots'
prove_mutation "scratch registers: a function that spills nothing never gets them" \
  src/compiler/native/regalloc_linear.iyi check_scratch_free \
  '  if fn.isa == isa_amd64 && !names_scratch?(fn)' \
  '  if false && fn.isa == isa_amd64 && !names_scratch?(fn)'
prove_mutation "scratch registers: a function that names one is given both" \
  src/compiler/native/regalloc_linear.iyi check_scratch_free \
  '  if fn.isa == isa_amd64 && !names_scratch?(fn)' \
  '  if fn.isa == isa_amd64 && true'
prove_mutation "scratch registers: a function that spills keeps the allocation that gave them away" \
  src/compiler/native/regalloc_linear.iyi check_scratch_free \
  '    unless trial.spilled? # scratch-for-spills-only' \
  '    unless false # scratch-for-spills-only'
prove_mutation "cold crossing: a block a branch guards runs as often as the block that guards it" \
  src/compiler/native/regalloc_linear.iyi check_cold_cross \
  '      cold[s] = cold[b] + step' \
  '      cold[s] = cold[b]'
prove_mutation "cold crossing: what a loop laid out with its test last holds counts as run every time" \
  src/compiler/native/regalloc_linear.iyi check_cold_cross \
  '      back = true if s <= b' \
  '      nil'
prove_mutation "cold crossing: a loop counts as ended more often than gone on with, when it calls" \
  src/compiler/native/regalloc_linear.iyi check_cold_cross \
  ' && !(depths[other] < depths[b] && depths[s] >= depths[b]) # coldness-turns, coldness-goes-on' \
  ' # coldness-turns, coldness-goes-on'
prove_mutation "cold crossing: a call ahead of a loop makes the loop rare" \
  src/compiler/native/regalloc_linear.iyi check_cold_cross \
  ' && (!turns[s] || turns[other]) && !(depths' \
  ' && !(depths'
prove_mutation "cold crossing: a way the program says is hardly ever gone counts as the other one" \
  src/compiler/native/regalloc_linear.iyi check_cold_cross \
  '      elsif s == fn.blocks[b].seldom # coldness-seldom' \
  '      elsif false # coldness-seldom'
prove_mutation "cold crossing: a value takes a caller-saved register across calls that run as often as the function" \
  src/compiler/native/regalloc_linear.iyi check_cold_cross \
  '      if reg < 0 && saves < @weights[iv] && saves < fresh # cheap-caller-save' \
  '      if reg < 0 && savable # cheap-caller-save'
prove_mutation "spill stores: a load of the slot between the two stores does not keep the first" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_overwritten \
  '        pending[slot] = -1 if slot >= 0 && slot <= top' \
  '        nil'
prove_mutation "spill stores: a branch between the two stores does not keep the first" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_overwritten \
  '      elsif block_branch?(fn.isa, inst) || table_branch?(fn.isa, inst) || leaves_block?(fn.isa, inst) || inst.terminator || !inst.asm.nil? || (inst.call && !block.eh_succs.empty?)' \
  '      elsif false'
prove_mutation "spill stores: a call between the two stores keeps the first" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_overwritten \
  ' || !inst.asm.nil? || (inst.call && !block.eh_succs.empty?)' \
  ' || !inst.asm.nil? || inst.call'
prove_mutation "spill stores: the store of a value that has a register is dropped" \
  src/compiler/native/regalloc_linear.iyi check_spill_store_overwritten \
  '        if slot >= 0 && slot <= top && spill[slot]
          if pending[slot] >= 0' \
  '        if slot >= 0 && slot <= top
          if pending[slot] >= 0'
prove_mutation "spill slots: a value takes the slot of one that still lives" \
  src/compiler/native/regalloc_linear.iyi check_spill_share \
  '      while !alone && ends[ending[done]] > starts[iv] # spill-share-disjoint' \
  '      while !alone && starts[ending[done]] > starts[iv] # spill-share-disjoint'
prove_mutation "spill slots: no value takes a slot given back" \
  src/compiler/native/regalloc_linear.iyi check_spill_share \
  '      while !alone && ends[ending[done]] > starts[iv] # spill-share-disjoint' \
  '      while false # spill-share-disjoint'
prove_mutation "spill slots: values share across unwind edges" \
  src/compiler/native/regalloc_linear.iyi check_spill_share \
  '    alone = !@fn.eh.nil? || @fn.blocks.any? { |block| !block.eh_succs.empty? } # spill-share-unwind' \
  '    alone = false # spill-share-unwind'
prove_mutation "spill joins: no value joins the one copied into it" \
  src/compiler/native/regalloc_linear.iyi check_spill_join \
  '    leader = alone ? nil : join_spilled(kept)' \
  '    leader = nil.as(Array(Int32)?)'
prove_mutation "spill joins: values whose spans meet share a slot" \
  src/compiler/native/regalloc_linear.iyi check_spill_join \
  '      return nil if !acc.empty? && lo <= acc[acc.size - 1]' \
  '      return nil if !acc.empty? && lo < 0'
prove_mutation "x86-64 layout: a jump to the next block is written" \
  src/compiler/native/amd64/encode_fn.iyi check_x86_layout \
  '    if last.target > at && last.target <= after # jump-to-next' \
  '    if false # jump-to-next'
prove_mutation "x86-64 layout: a branch over a jump to the next block is kept" \
  src/compiler/native/amd64/encode_fn.iyi check_x86_layout \
  '      if over.opcode == branch && over.target > at && over.target <= after && invert_branch(fn.isa, over) # branch-over-jump' \
  '      if false # branch-over-jump'
prove_mutation "x86-64 layout: every block a later one jumps back to is aligned" \
  src/compiler/native/amd64/encode_fn.iyi check_x86_layout \
  '  block_loop_nest(ways).header # loop-head-natural' \
  '  heads = fn.blocks.map { |_| false }
  ways.each_with_index { |way, at| way.each { |to| heads[to] = true if to <= at } }
  heads # loop-head-natural'
prove_mutation "x86-64 layout: slots keep the order they were made in" \
  src/compiler/native/frame.iyi check_x86_layout \
  '    order = sort_by_key(order, named)' \
  '    order = sort_by_key(order, named) if false'
prove_mutation "coff: a variable that starts as zero lies in .data" \
  src/compiler/native/driver.iyi check_coff_bss \
  'desc.object_format == ObjFormat::Coff) && !g.constant' \
  'false) && !g.constant'
prove_mutation "spill copies: a copy between two spilled values of different slots is dropped" \
  src/compiler/native/regalloc_linear.iyi check_spill_copy_slots \
  'fn.vreg_slot[d.reg] == fn.vreg_slot[s.reg] # copy-same-slot' \
  'true # copy-same-slot'
prove_mutation "spill copies: a copy between two spilled values of one slot is kept" \
  src/compiler/native/regalloc_linear.iyi check_spill_copy_slots \
  'fn.vreg_slot[d.reg] == fn.vreg_slot[s.reg] # copy-same-slot' \
  'false # copy-same-slot'
prove_mutation "peephole: a copy is read through its source after a call has clobbered the source" \
  src/compiler/native/amd64/peephole.iyi check_peephole_call_clobber \
  '      inst.clobbers.each { |r| involved = forget(copy_of, r, involved) }' \
  '      nil'
prove_mutation "peephole: a 64-bit value in memory is updated by an operation on its low half" \
  src/compiler/native/amd64/peephole.iyi check_memory_update \
  '(size == 64 || flags_wanted?(insts, k + 1)) # memory-update-width' \
  'flags_wanted?(insts, k + 1) # memory-update-width'
prove_mutation "peephole: the overflow of a 32-bit update answers for a 64-bit sum" \
  src/compiler/native/amd64/peephole.iyi check_memory_update \
  '(size == 64 || flags_wanted?(insts, k + 1)) # memory-update-width' \
  'size == 64 # memory-update-width'
prove_mutation "peephole: a slot is updated in place past another use of the slot" \
  src/compiler/native/amd64/peephole.iyi check_memory_update \
  '    return nil if i != j && (insts[i].uses.any? { |u| u.kind == OperandKind::FrameSlot && u.reg == slot.reg } || !(spilled[slot.reg] || memory_free?(amd64_op(insts[i].opcode), insts[i]))) # frame-rmw-between' \
  '    nil # frame-rmw-between'
prove_mutation "peephole: a slot whose address is taken is updated in place past a store" \
  src/compiler/native/amd64/peephole.iyi check_memory_update \
  '!(spilled[slot.reg] || memory_free?(' \
  '!(true || memory_free?('
prove_mutation "peephole: a stored constant loses what the address added" \
  src/compiler/native/amd64/peephole.iyi check_placed \
  'imm = (packed ? store_imm_disp(user.imm) : user.imm) + lea.imm' \
  'imm = packed ? store_imm_disp(user.imm) : user.imm + lea.imm'
prove_mutation "peephole: a stored constant loses its own distance from the address" \
  src/compiler/native/amd64/peephole.iyi check_placed \
  'imm = (packed ? store_imm_disp(user.imm) : user.imm) + lea.imm' \
  'imm = (packed ? 0_i64 : user.imm) + lea.imm'
prove_mutation "frame: a save is placed in a loop, so it runs again over a register the function has written" \
  src/compiler/native/frame.iyi check_placed \
  '      ok = !on_a_cycle?(succs, where) # shrink-wrap-once' \
  '      ok = true # shrink-wrap-once'
prove_mutation "encoder: a mask with bit 7 is asked of the low byte, whose sign it is" \
  src/compiler/native/amd64/encode.iyi check_mask_width \
  '  if rm < 4 && imm >= 0 && imm <= 127' \
  '  if rm < 4 && imm >= 0 && imm <= 255'
prove_mutation "encoder: a mask with bit 31 is asked of the low half, whose sign it is" \
  src/compiler/native/amd64/encode.iyi check_mask_width \
  '  size = 32 if size == 64 && imm >= 0' \
  '  size = 32 if size == 64'
prove_mutation "coalescing: keep uses live through every definition" \
  src/compiler/native/regalloc_linear.iyi check_coalescing \
  '        use_end = distinct_inputs_and_defs?(@fn.isa, inst) ? pos + 1 : pos' \
  '        use_end = pos + 1'
prove_mutation "coalescing: retain identity copies" \
  src/compiler/native/regalloc_linear.iyi check_coalescing \
  '    identity = true if dropped
    acc << inst unless identity' \
  '    identity = true if dropped
    acc << inst'
prove_mutation "copy merge: keep the identity copies it rewrote" \
  src/compiler/native/regalloc_linear.iyi check_copy_rename \
  '      next if identity
      insts[kept] = inst' \
  '      insts[kept] = inst'
prove_mutation "exclusive loop: a result may be an operand's register" \
  src/compiler/native/regalloc_linear.iyi check_exclusive_status \
  '        use_end = distinct_inputs_and_defs?(@fn.isa, inst) ? pos + 1 : pos' \
  '        use_end = pos'
if [ "$HOST_ID" = darwin-arm64 ]; then
  prove_mutation "linear: a register is given to an interval that overlaps an active one" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '      return false if span_taken?(row, @seg_lo[k], @seg_hi[k])' \
    '      return false if @seg_hi[k] < 0 && span_taken?(row, @seg_lo[k], @seg_hi[k])'
  prove_mutation "rewrite: a spilled operand is read without its reload" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '          reloads << reload_inst(fn, v, reg)' \
    '        # the reload is dropped'
  prove_mutation "linear: a value that crosses a call may take a caller-saved register" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '    callee = fp ? @callee_fpr_pool : @callee_pool' \
    '    callee = fp ? @callee_fpr_pool : @caller_pool + @callee_pool'
  prove_mutation "floating-point call: assign a caller-saved register across the call" \
    src/compiler/native/regalloc_linear.iyi check_fpr_output \
    '    callee = fp ? @callee_fpr_pool : @callee_pool' \
    '    callee = fp ? fp_allocatable_pool(regs_of(@fn)) : @callee_pool'
  prove_mutation "collector: a floating-point value across a call may take an fp register, and the assertion is off" \
    src/compiler/native/regalloc_linear.iyi check_pointer_output \
    '    callee = fp ? @callee_fpr_pool : @callee_pool' \
    '    callee = fp ? fp_allocatable_pool(regs_of(@fn)) : @callee_pool' \
    '      return if fp ? @pointer[iv] : @fn.vreg_rematerializable[iv]' \
    '      return if !fp && @fn.vreg_rematerializable[iv]' \
    '        if fp && @crossing[v] && @pointer[v]' \
    '        if false && fp && @crossing[v] && @pointer[v]'
else
  host_limited "runtime mutation: overlapping active intervals share a register (macOS arm64)"
  host_limited "runtime mutation: a spilled operand's reload is dropped (macOS arm64)"
  host_limited "runtime mutation: a call-crossing value takes a caller-saved register (macOS arm64)"
  host_limited "runtime mutation: a floating-point pointer crosses a call with the assertion disabled (macOS arm64)"
fi
prove_mutation "collector: a floating-point value across a call may take an fp register; the assertion catches it" \
  src/compiler/native/regalloc_linear.iyi check_pointer_collector \
  '      return if fp ? @pointer[iv] : @fn.vreg_rematerializable[iv]' \
  '      return if !fp && @fn.vreg_rematerializable[iv]'
prove_mutation "collector: a flagged value may take a floating-point register across a call; the assertion catches it" \
  src/compiler/native/regalloc_linear.iyi check_pointer_flag_collector \
  '      return if fp ? @pointer[iv] : @fn.vreg_rematerializable[iv]' \
  '      return if !fp && @fn.vreg_rematerializable[iv]'
prove_mutation "rewrite: the definition of a rematerializable constant with a register home is dropped" \
  src/compiler/native/regalloc_linear.iyi check_remat_home \
  '      if fn.vreg_home[v] < 0 && fn.vreg_rematerializable[v]' \
  '      if fn.vreg_rematerializable[v]'
prove_mutation "pin: a parameter is pinned to a register an asm input is staged into" \
  src/compiler/native/regalloc.iyi check_named_regs \
  '    pool << r unless named[r] # pin-skips-named-register' \
  '    pool << r # pin-skips-named-register'
prove_mutation "frame: a callee-saved register an asm input is staged into is not saved" \
  src/compiler/native/frame.iyi check_named_regs \
  '  saves = regs_of(fn).callee_gprs.to_a + regs_of(fn).callee_fprs.to_a' \
  '  saves = regs_of(fn).callee_fprs.to_a'
if [ "$HOST_ID" = darwin-arm64 ]; then
  prove_mutation "linear: a value live into a block that starts with a call is not counted as crossing it" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '        if inst.call || !(inst.asm.nil? || inst.asm.as(AsmBody).quiet) # collector-boundary' \
    '        if i > 0 && (inst.call || !(inst.asm.nil? || inst.asm.as(AsmBody).quiet)) # collector-boundary'
  prove_mutation "linear: a value live out of its block is not counted as crossing the block's call" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '      copy_words(live, @live_out[b])
      insts = @fn.blocks[b].insts
      unwind = unwind_live(b)' \
    '      live = bit_row(@vcount)
      insts = @fn.blocks[b].insts
      unwind = unwind_live(b)'
  prove_mutation "intervals: a value live out of a block ends before the block does" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '      each_bit(live) { |v| open_end[v] = last }' \
    '      each_bit(live) { |v| open_end[v] = @block_first[b] }'
  prove_mutation "intervals: a value live into a block laid out before its definition starts at the block's end (runtime)" \
    src/compiler/native/regalloc_linear.iyi check_linear_outputs \
    '        close_segment(v, first, open_end[v])' \
    '        nil'
else
  host_limited "runtime mutation: a value live into a call-headed block is not counted as crossing (macOS arm64)"
  host_limited "runtime mutation: a value live out of its block is not counted as crossing its call (macOS arm64)"
  host_limited "runtime mutation: a value live out of a block ends before the block does (macOS arm64)"
  host_limited "runtime mutation: a value live into a block laid out before its definition starts at the block's end (macOS arm64)"
fi
prove_mutation "hoisting: a constant moves into the block that reads it, not into its preheader" \
  src/compiler/native/mir_const.iyi check_mir_constants \
  '    target[b] = pre[best] if best >= 0' \
  '    target[b] = b if best >= 0'
prove_mutation "rematerialization: a spilled constant is rebuilt with the wrong immediate" \
  src/compiler/native/regalloc_linear.iyi check_mir_constants \
  '  m = new_literal(fn.isa, fn.vreg_remat[v])' \
  '  m = new_literal(fn.isa, fn.vreg_remat[v] + 1_i64)'
prove_mutation "rematerialization: a value written twice is taken for one number" \
  src/compiler/native/regalloc_linear.iyi check_numbers_again \
  ' && writes[op.reg] == 1 && ' \
  ' && '
prove_mutation "rematerialization: a negative 32-bit number is made again in 64 bits" \
  src/compiler/native/regalloc_linear.iyi check_numbers_again \
  '      next unless inst.size == 64 || (inst.imm >= 0_i64 && inst.imm <= 2147483647_i64) # number-whole' \
  '      nil # number-whole'
prove_mutation "peephole: what a branch reads is not live in the block ahead of it" \
  src/compiler/native/amd64/peephole.iyi check_peephole_branch \
  '        live = live | (rows[targets[e]] & unwritten[e]) # read-at-target-through' \
  '        nil # read-at-target-through'
prove_mutation "peephole: what a branch reads is dropped in its own block" \
  src/compiler/native/amd64/peephole.iyi check_peephole_branch \
  '        live = (live & ~writes) | reads_of(inst, op) | target_reads(inst, rows)' \
  '        live = (live & ~writes) | reads_of(inst, op)'
prove_mutation "peephole: a result is moved out of the register a branch reads it from" \
  src/compiler/native/amd64/peephole.iyi check_peephole_branch \
  '    live = live | target_reads(inst, rows)' \
  '    nil'
prove_mutation "peephole: an address is folded past a branch that reads it" \
  src/compiler/native/amd64/peephole.iyi check_peephole_branch \
  '    return -1 if (target_reads(inst, rows) & r) != 0_u64 # address-over-branch' \
  '    nil # address-over-branch'
prove_mutation "spill scratch: one register fewer than the largest instruction needs" \
  src/compiler/native/regalloc_linear.iyi check_mir_constants \
  '  largest # spill-scratch-count' \
  '  largest - 1 # spill-scratch-count'
prove_mutation "crossing: a value live into a block with a boundary counts as crossing it" \
  src/compiler/native/regalloc_linear.iyi check_dead_call_crossing \
  $'      copy_words(live, @live_out[b])\n      insts = @fn.blocks[b].insts\n      unwind = unwind_live(b)' \
  $'      live = Array(UInt64).new(@live_out[b].size) { |w| @live_out[b][w] | @live_in[b][w] }\n      insts = @fn.blocks[b].insts\n      unwind = unwind_live(b)'
prove_mutation "lone register: a value across one call takes a callee-saved register of its own" \
  src/compiler/native/regalloc_linear.iyi check_lone_save \
  '    return unless used.size == 1 # lone-register' \
  '    return # lone-register'
prove_mutation "lone register: a value across two calls of a run is saved around both" \
  src/compiler/native/regalloc_linear.iyi check_lone_save \
  '      return if saves > 2_i64 * entry_frequency || (@crossing[v] && !savable?(v)) # lone-register-cost' \
  '      return if @crossing[v] && !savable?(v) # lone-register-cost'
prove_mutation "lone register: a value moved out of a callee-saved register is not saved around the call" \
  src/compiler/native/regalloc_linear.iyi check_lone_save \
  '      @saver[v] = @crossing[v] # lone-register-saves' \
  '      @saver[v] = false # lone-register-saves'
prove_mutation "set aside: nothing is" \
  src/compiler/native/regalloc_linear.iyi check_set_aside \
  '  return again if aside.cost < scan.spill_cost && again.spill_cost < scan.spill_cost - aside.cost # aside-gain' \
  '  # aside-gain'
prove_mutation "set aside: a value is not read again where the rare way ends" \
  src/compiler/native/regalloc_linear.iyi check_set_aside \
  '          behind[b] << access(true, v, slot)' \
  '          nil'
prove_mutation "rare copy: a value across a call is merged with one that is across none on a way seldom taken" \
  src/compiler/native/regalloc_linear.iyi check_copy_rare \
  '      apart = bit?(across, d) != bit?(across, s) && (cold ||= block_coldness(fn, scan.succs, scan.loops.depth))[cand_at[k]] > 0 # coalesce-rare-copy' \
  '      apart = false # coalesce-rare-copy'
prove_mutation "rare copy: a copy of a block every run makes is left too" \
  src/compiler/native/regalloc_linear.iyi check_copy_rare \
  '      apart = bit?(across, d) != bit?(across, s) && (cold ||= block_coldness(fn, scan.succs, scan.loops.depth))[cand_at[k]] > 0 # coalesce-rare-copy' \
  '      apart = bit?(across, d) != bit?(across, s) # coalesce-rare-copy'
prove_mutation "copy renaming: a source redefined while the destination is live does not block the merge" \
  src/compiler/native/regalloc_linear.iyi check_copy_rename \
  '          conflict[s_k] = true if bit?(live, cand_dst[s_k])' \
  '          conflict[s_k] = false if bit?(live, cand_dst[s_k])'
prove_mutation "spilled copy: a copy between a spilled value and a fixed register goes through scratch" \
  src/compiler/native/regalloc_linear.iyi check_spill_copies \
  '      if d.kind == OperandKind::Physical && d.reg >= 0 && d.reg < 31 && !member?(regs.reserved, d.reg) && s.kind == OperandKind::Virtual && spilled_gpr?(fn, s.reg)' \
  '      if false && d.kind == OperandKind::Physical && d.reg >= 0 && d.reg < 31 && !member?(regs.reserved, d.reg) && s.kind == OperandKind::Virtual && spilled_gpr?(fn, s.reg)'
prove_mutation "dead spill stores: a store to a slot that no reload reads is kept" \
  src/compiler/native/regalloc_linear.iyi check_spill_copies \
  '  drop_dead_spill_stores(fn)' \
  '  nil'
prove_mutation "stale copy: a store from a fixed register leaves the value's cached scratch copy standing" \
  src/compiler/native/regalloc_linear.iyi check_stale_copy \
  '        gprs.each { |r| cache[r] = -1 if cache[r] == d.reg } # fixed-store-invalidates-reload' \
  '        nil # fixed-store-invalidates-reload'
prove_mutation "coalescing: ignore early-clobber input and output overlap" \
  src/compiler/native/regalloc_linear.iyi check_cross_target \
  '      if distinct_inputs_and_defs?(fn.isa, inst) # coalesce-distinct-inputs' \
  '      if false && distinct_inputs_and_defs?(fn.isa, inst) # coalesce-distinct-inputs'
prove_mutation "coalescing: merge an x86 tied result with its other live input" \
  src/compiler/native/regalloc_linear.iyi check_cross_target \
  '    unless conflict[k] || taken[d] || taken[s]' \
  '    unless (conflict[k] && fn.name != "tied") || taken[d] || taken[s]'
prove_mutation "spilled copy: load directly into a reserved physical register" \
  src/compiler/native/regalloc_linear.iyi check_cross_target \
  'd.reg < 31 && !member?(regs.reserved, d.reg)' \
  'd.reg < 31 && true'
prove_mutation "spilled copy: store directly from a reserved physical register" \
  src/compiler/native/regalloc_linear.iyi check_cross_target \
  's.reg < 31 && !member?(regs.reserved, s.reg)' \
  's.reg < 31 && true'
prove_mutation "hoisting: a constant used only as an argument copy is hoisted anyway" \
  src/compiler/native/mir_const.iyi check_mir_constants \
  ' && other_use[inst.defs[0].reg]' \
  ' && true'
prove_mutation "hoisting: an x86-64 number an instruction holds is moved too" \
  src/compiler/native/mir_const.iyi check_mir_constants \
  '  value < -2147483648_i64 || value > 4294967295_i64' \
  '  true'
prove_mutation "hoisting: x86-64's wide numbers stay in their loops" \
  src/compiler/native/target.iyi check_mir_constants \
  '  isa == isa_aarch64 || isa == isa_amd64' \
  '  isa == isa_aarch64'
prove_mutation "hoisting: a wide number read twice in one block is built twice" \
  src/compiler/native/mir_const.iyi check_mir_constants \
  '          mark_remat(fn, first.as(Int32), inst.imm) if target[b] < 0' \
  '          acc << inst if target[b] < 0'
echo "mutation totals: $mutation_caught/$mutation_total detected"
echo "a mutation that changes nothing is refused by the proof helper:"
[ ! -e "$NATIVE_SIGNATURE_FAILURE_FILE" ] || fail "a native executable failed signature verification"
mutate src/compiler/native/regalloc_linear.iyi "$WORK/noop.src" \
  'def member?(list : Array(Int32), x : Int32) : Bool' 'def member?(list : Array(Int32), x : Int32) : Bool' >"$WORK/noop.log" 2>&1
noop_result=$?
if [ "$noop_result" -eq 3 ] && grep -Fq 'PATCH CHANGED NOTHING' "$WORK/noop.log"; then
  echo "refused: the same text on both sides"
else
  cat "$WORK/noop.log"
  fail "the proof helper did not specifically reject the no-op mutation"
fi

echo
if [ "$failed" -eq 0 ]; then
  echo "== ALL REGISTER ALLOCATION CHECKS PASSED"
  exit 0
fi
echo "== SOME REGISTER ALLOCATION CHECKS FAILED"
exit 1

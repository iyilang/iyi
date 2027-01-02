# Shared by the two parts of the calls gate, bench/selfhost_lower_calls_1_exercise.sh and
# bench/selfhost_lower_calls_2_exercise.sh. They were one gate until it took 4,645 s of a Linux shard's 5,400 on a
# slow runner (run 47488069430). Sourced, not run: each part sources it after `set -u` and REPO, in its own process
# and workspace. It holds the setup (host, paths, mutation helpers, the workspace, the hosted module's normalisers,
# the waiting fixtures), the port driver's build, the comparison of every fixture with the hosted module, the
# LLVM-binding refusals, the mutation check the proofs of both parts call, and the verdict. Each part builds the
# driver and makes the comparison itself: the comparison writes the hosted modules and the unmutated port's
# summaries that lower_calls_check reads.
status=0
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
if [ "$HOST_OS" = windows ]; then PROBE_IYI_PATH="$REPO_NATIVE;$REPO_NATIVE/src"; else PROBE_IYI_PATH="$REPO_NATIVE:$REPO_NATIVE/src"; fi
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/lower_oracle.sh"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1

run_fixture_status() {
  [ -n "$PY" ] || { echo 'INVALID: Python is required to distinguish exits from signals'; return 2; }
  "$PY" - "$(native_path "$1")" "$(native_path "$2")" "$(native_path "$3")" <<'PY'
import subprocess
import sys
try:
    with open(sys.argv[2], "wb") as output:
        result = subprocess.run([sys.argv[1]], stdout=output, stderr=subprocess.STDOUT, timeout=30)
except (OSError, subprocess.TimeoutExpired) as error:
    print("INVALID: fixture did not complete:", error)
    sys.exit(2)
if result.returncode < 0 or result.returncode > 255:
    print("INVALID: fixture terminated abnormally:", result.returncode)
    sys.exit(2)
with open(sys.argv[3], "w") as status:
    status.write(str(result.returncode))
PY
}

summary_check() {
  local rc=0
  if [ ! -f "$1" ] || [ ! -r "$1" ]; then
    echo "INVALID: missing or unreadable comparison: $1"
    return 2
  fi
  awk '/^SUMMARY identical=[0-9]+ total=[0-9]+ module=[01]$/ {
    split($2,a,"="); split($3,b,"="); split($4,c,"=")
    if (b[2] == 0) invalid=1
    if (a[2] != b[2] || c[2] != 1) bad=1
    n++
  } END { if (n != 1 || invalid) exit 43; if (bad) exit 42 }' "$1" || rc=$?
  case "$rc" in
    0) return 0 ;;
    42) echo "decisive: comparison differs in $1"; return 1 ;;
    *) echo "INVALID: comparison summary unavailable (awk exit $rc): $1"; return 2 ;;
  esac
}

calls_run_lower() {
  local driver="$1" fixture="$2" out="$3" err="$4" site="${5:-}" message="${6:-}" result=0
  "$driver" lower "$REPO_NATIVE/bench/fixtures/$fixture.iyi" "$WORK_NATIVE/$fixture.oracle.ll" > "$out" 2>"$err" || result=$?
  if [ "$result" -eq 0 ]; then return 0; fi
  if [ -n "$message" ] && summary_check "$WORK/$fixture.port.out" >/dev/null &&
     expected_refusal "$result" "$err" "$site" "$message"; then
    echo "decisive: $fixture: $(refusal_note "$result" "$err")"
    return 1
  fi
  echo "INVALID: $fixture failed outside its expected refusal"
  cat "$out" "$err"
  return 2
}

normalize_switches() {
  awk '
    in_switch {
      if ($0 ~ /^[[:space:]]*][[:space:]]*$/) { print line " ]"; in_switch=0; next }
      if ($0 !~ /^[[:space:]]*i[0-9]+ -?[0-9]+, label %[^[:space:]]+[[:space:]]*$/) { bad=1; exit 1 }
      sub(/^[[:space:]]*/, "")
      line=line (count++ ? ", " : " ") $0
      next
    }
    /switch .*\[$/ { line=$0; in_switch=1; count=0; next }
    { print }
    END { if (in_switch || bad) exit 1 }
  '
}

# Hosted in? splat formals use file-hashed temporary names; the port names
# them $splat_N. Rename only those formal SSA names and their uses, separately
# for each in? function, before comparing every instruction.
normalize_splat_formals() {
  awk '
    function replace_name(line, from, to,   result, tail, at, following) {
      result = ""; tail = line
      while ((at = index(tail, from)) > 0) {
        following = substr(tail, at + length(from), 1)
        if (following != "" && following ~ /[[:alnum:]$_.-]/) {
          result = result substr(tail, 1, at + length(from) - 1)
        } else {
          result = result substr(tail, 1, at - 1) to
        }
        tail = substr(tail, at + length(from))
      }
      return result tail
    }
    /^define / {
      for (key in names) delete names[key]
      count = 0; rest = $0
      if (index($0, "#in?<") > 0 || index($0, ".23.in.3F..3C.") > 0) {
        while (match(rest, /%__temp_[0-9a-f]+_[0-9]+/)) {
          name = substr(rest, RSTART, RLENGTH)
          following = substr(rest, RSTART + RLENGTH, 1)
          if ((following == "" || following !~ /[[:alnum:]$_.-]/) && !(name in names))
            names[name] = "%$splat_" ++count
          rest = substr(rest, RSTART + RLENGTH)
        }
      }
    }
    {
      for (key in names) $0 = replace_name($0, key, names[key])
      print
    }
    /^}$/ { for (key in names) delete names[key] }
  '
}
switch_result="$(printf '  switch i32 %%x, label %%else [\n    i32 1, label %%a\n    i32 2, label %%b\n  ]\n' | normalize_switches)"
if [ "$switch_result" != '  switch i32 %x, label %else [ i32 1, label %a, i32 2, label %b ]' ] ||
   printf 'switch i32 %%x, label %%else [\n i32 1, label %%a\n' | normalize_switches >/dev/null ||
   printf 'switch i32 %%x, label %%else [\n nonsense\n]\n' | normalize_switches >/dev/null; then
  echo "switch normalization regression"
  exit 1
fi

# Fixtures with a named, intentionally unsupported refusal belong here until
# their hosted and port modules agree.
WAITING_FIXTURES=""
waiting_reason() {
  case "$1" in
    *) printf "%s" "" ;;
  esac
}

trap 'rm -rf "$WORK"' EXIT

# Section 1 of each part: the port driver, built from this checkout's source.
calls_build_port() {
  if ! "$IYI" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/port.build.log" 2>&1; then
    echo "the port driver failed to build:"
    awk '!/^ld: warning/ && NR<=20' "$WORK/port.build.log"
    exit 1
  fi
  echo "  driver built"
}

# Section 2 of each part: each fixture's hosted module against the port's lowering. It writes each fixture's hosted
# module ($WORK/NAME.ll and NAME.oracle.ll) and the unmutated port's comparison (NAME.port.out), which the checks
# and mutation proofs read. It counts passed, waiting and diverged, lists the fixtures lowered identically in e2e,
# and sets status to 1 unless every fixture passed or waits by name.
calls_fixture_comparison() {
  passed=0
  waiting=0
  e2e=""
  diverged=0
  for fixture in "$REPO"/bench/fixtures/lowcall_*.iyi "$REPO"/bench/fixtures/lowdecl_*.iyi; do
    name="$(basename "$fixture" .iyi)"
    oracle_target=()
    oracle_output="$WORK_NATIVE/$name$EXE"
    if [ "$HOST_ID" != darwin-arm64 ]; then
      oracle_target=(--cross-compile --target aarch64-apple-darwin)
      oracle_output="$WORK_NATIVE/$name.o"
    fi
    if ! "$IYI" build ${oracle_target[@]+"${oracle_target[@]}"} --prelude empty --emit llvm-ir --no-debug -o "$oracle_output" "$(native_path "$fixture")" > "$WORK/$name.oracle.log" 2>&1 || [ ! -s "$WORK/$name.ll" ]; then
      echo "  $name: the hosted compiler did not emit its module (see $WORK/$name.oracle.log)"
      diverged=$((diverged + 1))
      continue
    fi
    if ! awk "$CALL_TYPES" "$WORK/$name.ll" | normalize_switches > "$WORK/$name.oracle.pre-splat.ll" ||
       ! normalize_splat_formals < "$WORK/$name.oracle.pre-splat.ll" > "$WORK/$name.oracle.ll"; then
      echo "  $name: malformed hosted module normalization"
      diverged=$((diverged + 1))
      continue
    fi

    if ! "$WORK/port$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/$name.port.out" 2> "$WORK/$name.port.err"; then
      reason="$(awk 'NR==1' "$WORK/$name.port.err")"
      expected="$(waiting_reason "$name")"
      if [ -n "$expected" ]; then
        case "$reason" in
          *"$expected"*)
            echo "  $name: WAITING, $expected (S1wDefaults3 expansion, S2d13Primitives Proc primitive): $reason"
            waiting=$((waiting + 1))
            ;;
          *)
            echo "  $name: unexpected refusal: $reason"
            diverged=$((diverged + 1))
            ;;
        esac
      else
        echo "  $name: REFUSED: $reason"
        diverged=$((diverged + 1))
      fi
      continue
    fi
    echo "  $name:"
    awk '!/^SUMMARY/ { print "    " $0 }' "$WORK/$name.port.out"
    summary="$(awk '/^SUMMARY/ { print }' "$WORK/$name.port.out")"
    identical="$(echo "$summary" | awk '{ split($2, a, "="); print a[2] }')"
    total="$(echo "$summary" | awk '{ split($3, a, "="); print a[2] }')"
    module="$(echo "$summary" | awk '{ split($4, a, "="); print a[2] }')"
    if [ -n "$total" ] && [ "$total" -gt 0 ] && [ "$identical" = "$total" ] && [ "$module" = 1 ]; then
      if [ -n "$(waiting_reason "$name")" ]; then
        echo "    $name: now identical to the hosted module: remove it from WAITING_FIXTURES"
        diverged=$((diverged + 1))
      fi
      echo "    $name: PASSED, $identical of $total functions identical"
      passed=$((passed + 1))
      e2e="$e2e $name"
    else
      echo "    $name: DIVERGED, $identical of $total functions identical"
      diverged=$((diverged + 1))
    fi
  done
  echo "  fixtures: $passed passed, $waiting waiting (named), $diverged diverged or refused"
  if [ "$diverged" -gt 0 ] || [ "$passed" -eq 0 ]; then
    status=1
  fi
}

# LLVM bindings must lower to instructions, with malformed bindings refused before linking.
intrinsic_refusal_checks() {
  local driver="$1" pair name expected
  for pair in \
    "unknown|the lib fun vzeroall binds llvm.x86.avx.vzeroall, which is not an intrinsic this compiler knows: bind a C function that does the same" \
    "varargs|the lib fun ceil binds the LLVM intrinsic llvm.ceil.f64 with variadic arguments" \
    "argument|the lib fun ceil declares the LLVM intrinsic llvm.ceil.f64 as double (float), and the intrinsic is double (double)" \
    "result|the lib fun ceil declares the LLVM intrinsic llvm.ceil.f64 as float (double), and the intrinsic is double (double)" \
    "aggregate|the lib fun sadd declares the LLVM intrinsic llvm.sadd.with.overflow.i32 as"; do
    name="lowcallwait_intrinsic_${pair%%|*}"
    expected="${pair#*|}"
    if "$driver" emit "$REPO_NATIVE/bench/fixtures/$name.iyi" "$WORK_NATIVE/lowcall_clib_intrinsics.oracle.ll" > "$WORK/$name.out" 2> "$WORK/$name.err"; then
      echo "  $name: port unexpectedly accepted"
      return 1
    fi
    if ! grep -Fq -- "$expected" "$WORK/$name.err"; then
      echo "  $name: expected refusal missing: $(awk 'NR==1' "$WORK/$name.err")"
      return 1
    fi
  done
}

# The check rebuilds the driver from the patched source and requires every call fixture
# to match the hosted module exactly. It returns 0 only on the unmutated behaviour.
# Keep diagnostics past WORK cleanup. An invalid mutant must fail the proof,
# while a failed baseline must still return nonzero to its caller.
invalid_mutation() {
  { echo "INVALID MUTANT: $1"; cat "$1"; } | tee -a "$WORK/general-mutation.invalid" >&2
  return 2
}
lower_calls_check() {
  local expected_mutant_refusal="${1:-}" expected_fixture="${2:-}" expected_site="${3:-src/compiler/lower/pending.iyi}" expected_source_line="${4:-}" expected_stack="${5:-}" result
  if ! "$IYI" build -o "$WORK_NATIVE/mut$EXE" "$REPO_NATIVE/bench/selfhost_lower_calls_exercise.iyi" > "$WORK/mut.build.log" 2>&1; then
    invalid_mutation "$WORK/mut.build.log"
    return $?
  fi
  for fixture in "$REPO"/bench/fixtures/lowcall_*.iyi; do
    name="$(basename "$fixture" .iyi)"
    if [ -n "$(waiting_reason "$name")" ]; then
      "$WORK/mut$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/mut.out" 2> "$WORK/mut.err" && return 1
      expected="$(waiting_reason "$name")"
      awk -v expected="$expected" 'index($0, expected) { found = 1 } END { exit !found }' "$WORK/mut.err" || return 1
      continue
    fi
    "$WORK/mut$EXE" lower "$(native_path "$fixture")" "$WORK_NATIVE/$name.oracle.ll" > "$WORK/mut.out" 2>"$WORK/mut.err"
    result=$?
    if [ "$result" -ne 0 ]; then
      if [ -n "$expected_mutant_refusal" ] &&
         { [ -z "$expected_fixture" ] || case " $expected_fixture " in *" $name "*) true ;; *) false ;; esac; } &&
         summary_check "$WORK/$name.port.out" >/dev/null &&
         expected_refusal "$result" "$WORK/mut.err" "$expected_site" "$expected_mutant_refusal"; then
        if [ "$expected_site" = refuse_port ]; then
          if [ -z "$expected_source_line" ] ||
             ! awk -v prefix="  source: $(native_path "$fixture"):$expected_source_line:" 'index($0, prefix) == 1 && substr($0, length(prefix) + 1) ~ /^[0-9]+$/ { found=1 } END { exit !found }' "$WORK/mut.err"; then
            echo "INVALID: $name lacks the required localized source diagnostic"
            cat "$WORK/mut.err"
            return 2
          fi
        fi
        if [ -n "$expected_stack" ]; then
          # A host listed for this frame prints a panic with no stack frames at all, so the frame cannot be named
          # there (bench/selfhost_lower_calls_provenance.known, an exact list: the frame appearing, or any frame,
          # fails until the row is removed).
          stack_known="$(awk -v host="$HOST_ID" -v frame="$expected_stack" '$1 == host && $2 == frame { print; exit }' "$REPO/bench/selfhost_lower_calls_provenance.known")"
          if [ -n "$stack_known" ]; then
            if grep -Eq '0x[0-9a-fA-F]{6,}' "$WORK/mut.err" || grep -Fq "$expected_stack" "$WORK/mut.err"; then
              echo "INVALID: $name now prints stack frames on $HOST_ID: remove its row from bench/selfhost_lower_calls_provenance.known"
              cat "$WORK/mut.err"
              return 2
            fi
            host_limited "lower_calls: the panic on $HOST_ID prints no stack frames, so $expected_stack is not checked as its provenance"
          elif ! grep -Fq "$expected_stack" "$WORK/mut.err"; then
            echo "INVALID: $name lacks the expected diagnostic provenance"
            cat "$WORK/mut.err"
            return 2
          fi
        fi
        echo "decisive: $name: $(refusal_note "$result" "$WORK/mut.err")"
        return 1
      fi
      echo "INVALID: calls mutant failed outside its expected comparison ($name)"
      cat "$WORK/mut.err"
      return 2
    fi
    summary_check "$WORK/mut.out" || return $?
  done
  return 0
}

# The end of each part: a mutation driver that did not build fails it, and the part's verdict is its exit status.
calls_verdict() {
  if [ -e "$WORK/general-mutation.invalid" ]; then
    echo "  FAIL: a mutation driver could not be built or verified; behavioral detection is unproven"
    cat "$WORK/general-mutation.invalid"
    status=1
  fi

  echo
  if [ "$status" -eq 0 ]; then
    echo "lowering of calls and functions, part $1: all checks hold"
  else
    echo "lowering of calls and functions, part $1: FAILED (see above)"
  fi
  exit "$status"
}

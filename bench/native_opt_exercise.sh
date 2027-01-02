#!/usr/bin/env bash
# LLVM-free IR optimizer fixtures, scaling, and mutation proofs.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. "$REPO/bench/lib/host.sh" || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_VERIFY_PASSES IYI_TIME_PASSES

WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-opt.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
failed=0
fail() { echo "FAIL: $*" >&2; failed=1; }
DRV="$WORK/iyi-opt$EXE"
MUTANT="$WORK/mutant$EXE"
FIXTURES="$REPO/bench/fixtures/opt"

build_driver() {
  ./bin/iyi build -o "$(native_path "$1")" src/compiler/tools/ir_opt.iyi >"$WORK/build.log" 2>&1
}

# A missing .out.ir means the canonical input is expected unchanged.
fixture_check() {
  local pass="$1" name="$2" changed="$3" folder="${4:-$1}" file expected
  file="$FIXTURES/$folder/$name.ir"
  expected="$FIXTURES/$folder/$name.out.ir"
  if [ ! -f "$file" ]; then fail "missing fixture $pass/$name.ir"; return; fi
  if [ "$changed" = changed ] && [ ! -f "$expected" ]; then
    fail "missing changed-output golden $pass/$name.out.ir"; return
  fi
  if [ "$changed" = keep ] && [ -f "$expected" ]; then
    fail "keep fixture unexpectedly has an output golden: $pass/$name"; return
  fi
  [ -f "$expected" ] || expected="$file"
  if ! "$DRV" print "$(native_path "$expected")" >"$WORK/expected.ir" 2>"$WORK/expected.err"; then
    fail "cannot parse golden $pass/$name"; cat "$WORK/expected.err" >&2; return
  fi
  if ! "$DRV" run --verify-each "$pass" "$(native_path "$file")" >"$WORK/actual.ir" 2>"$WORK/actual.err"; then
    fail "$pass/$name failed to run or verify"; cat "$WORK/actual.err" >&2; return
  fi
  if ! cmp -s "$WORK/expected.ir" "$WORK/actual.ir"; then
    fail "$pass/$name differs from its golden"
    diff -u "$WORK/expected.ir" "$WORK/actual.ir" >&2 || true
    return
  fi
  if ! "$DRV" run --verify-each "$pass" "$(native_path "$file")" >"$WORK/second.ir" 2>"$WORK/second.err"; then
    fail "$pass/$name determinism run failed"; cat "$WORK/second.err" >&2; return
  fi
  if ! cmp -s "$WORK/actual.ir" "$WORK/second.ir"; then
    fail "$pass/$name is nondeterministic"; return
  fi
  if ! "$DRV" run --verify-each "$pass" "$(native_path "$WORK/actual.ir")" >"$WORK/again.ir" 2>"$WORK/again.err"; then
    fail "$pass/$name idempotence run failed"; cat "$WORK/again.err" >&2; return
  fi
  if ! cmp -s "$WORK/actual.ir" "$WORK/again.ir"; then
    fail "$pass/$name is not idempotent"
    diff -u "$WORK/actual.ir" "$WORK/again.ir" >&2 || true
    return
  fi
  echo "  ok: $pass/$name"
}

# Record each new fixture both after its individual pass and after the full
# release tier. The stats command reports instructions and blocks before/after.
fixture_stats() {
  local pass="$1" file="$2"
  echo "  stats $pass/$(basename "$file") pass"
  "$DRV" stats "$pass" "$(native_path "$file")" || fail "stats failed for $pass/$file"
  echo "  stats $pass/$(basename "$file") release"
  "$DRV" stats release "$(native_path "$file")" || fail "release stats failed for $pass/$file"
}

# The status is written before doing work, and changed only once the mutant's
# behavior is observed. Older mutation.sh counts every nonzero as caught, so
# the caller separately requires status 1, never a build/runtime failure (2).
# 1 when the random functions show that the mutant's pass changes what one of them does.
flow_mutation_check() {
  local label="$1" passes="$2" rc=0
  printf '2\n' >"$WORK/$label.status"
  if ! build_driver "$MUTANT"; then
    echo "mutant $label did not build" >&2; cat "$WORK/build.log" >&2; return 2
  fi
  "$PY" "$(native_path "$REPO/bench/native_opt_flow.py")" "$(native_path "$MUTANT")" "$passes" 0 3000 >"$WORK/flow.log" 2>&1 || rc=$?
  tail -n 2 "$WORK/flow.log" >&2
  [ "$rc" -ne 1 ] || grep -Eq '^seed [0-9]+: ' "$WORK/flow.log" || rc=2
  printf '%s\n' "$rc" >"$WORK/$label.status"
  return "$rc"
}

mutation_check() {
  local label="$1" pass="$2" name="$3" folder="${4:-$2}" option="${5:-}" status="$WORK/$1.status" rc=0 expected
  printf '2\n' >"$status"
  if ! build_driver "$MUTANT"; then
    echo "mutant $label did not build" >&2; cat "$WORK/build.log" >&2; return 2
  fi
  expected="$FIXTURES/$folder/$name.out.ir"
  [ -f "$expected" ] || expected="$FIXTURES/$folder/$name.ir"
  if ! "$DRV" print "$(native_path "$expected")" >"$WORK/mut-expected.ir" 2>"$WORK/mut-expected.err"; then
    echo "cannot print golden for $label" >&2; return 2
  fi
  "$PY" - "$(native_path "$MUTANT")" "$pass" "$(native_path "$FIXTURES/$folder/$name.ir")" \
    "$(native_path "$WORK/mut-actual.ir")" "$(native_path "$WORK/mut-actual.err")" "$option" <<'PY' || rc=$?
import subprocess, sys
binary, name, source, output, error, option = sys.argv[1:]
try:
    with open(output, 'wb') as out, open(error, 'wb') as err:
        result = subprocess.run([binary, 'run', '--no-verify'] + ([option] if option else []) + [name, source],
                                stdout=out, stderr=err, timeout=60)
except (OSError, subprocess.TimeoutExpired) as exc:
    print('mutant execution unavailable:', exc, file=sys.stderr)
    sys.exit(2)
sys.exit(result.returncode if result.returncode in (0, 1, 2) else 2)
PY
  if [ "$rc" -ne 0 ]; then
    if [ "$label" = M3 ] && grep -Fq 'BUG: erase of a used value' "$WORK/mut-actual.err"; then
      printf '1\n' >"$status"; return 1
    fi
    if { [ "$label" = FO4 ] || [ "$label" = RG12 ]; } && grep -Fq 'arithmetic overflow' "$WORK/mut-actual.err"; then
      printf '1\n' >"$status"; return 1
    fi
    if [ "$label" = TH13 ] && grep -Fq 'BUG: operand use already registered' "$WORK/mut-actual.err"; then
      printf '1\n' >"$status"; return 1
    fi
    if [ "$label" = SK21 ] && grep -Fq 'BUG: block sink is not in' "$WORK/mut-actual.err"; then
      printf '1\n' >"$status"; return 1
    fi
    if [ "$label" = UW7 ] && grep -Fq 'a value is used but not defined' "$WORK/mut-actual.err"; then
      printf '1\n' >"$status"; return 1
    fi
    if [ "$label" = TH15 ] && grep -Fq 'Cast from Nil to Int32 failed' "$WORK/mut-actual.err"; then
      printf '1\n' >"$status"; return 1
    fi
    echo "mutant $label could not be run (status $rc)" >&2
    cat "$WORK/mut-actual.err" >&2
    return 2
  fi
  if cmp -s "$WORK/mut-expected.ir" "$WORK/mut-actual.ir"; then
    printf '0\n' >"$status"
    return 0
  fi
  printf '1\n' >"$status"
  return 1
}

# A pass that changed a function without saying so is found by the verifier's own tables alone: 1 when the mutant, run
# with --verify-each, ends saying the uses changed unsaid.
unsaid_mutation_check() {
  local label="$1" pass="$2" name="$3" status="$WORK/$1.status"
  printf '2\n' >"$status"
  if ! build_driver "$MUTANT"; then
    echo "mutant $label did not build" >&2; cat "$WORK/build.log" >&2; return 2
  fi
  if "$MUTANT" run --verify-each "$pass" "$(native_path "$FIXTURES/$pass/$name.ir")" >/dev/null 2>"$WORK/mut-actual.err"; then
    printf '0\n' >"$status"; return 0
  fi
  if ! grep -Fq 'changed unsaid' "$WORK/mut-actual.err"; then
    cat "$WORK/mut-actual.err" >&2; return 2
  fi
  printf '1\n' >"$status"
  return 1
}

# These fixtures are generated under WORK so the guard exercises large or
# specially ordered control flow without adding generated files to the tree.
generated_mutation_check() {
  local FIXTURES="$WORK/s6p-fixtures"
  mutation_check "$@"
}

# A build or execution failure is not a caught graph-complexity mutation.
call_graph_mutation_check() {
  local label="$1" status="$WORK/$1.status" rc=0
  printf '2\n' >"$status"
  if ! build_driver "$MUTANT"; then
    echo "mutant $label did not build" >&2; cat "$WORK/build.log" >&2; return 2
  fi
  "$PY" - "$(native_path "$MUTANT")" "$(native_path "$WORK/call-edges-mut-small.ir")" \
    "$(native_path "$WORK/call-edges-mut-large.ir")" "$(native_path "$WORK/$label.ratio")" <<'PY' || rc=$?
import subprocess, sys
binary, small_path, large_path, result_path = sys.argv[1:]
counts = []
for path in (small_path, large_path):
    try:
        result = subprocess.run([binary, 'call-edges', path], stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=180)
        if result.returncode != 0:
            raise RuntimeError(result.stderr.decode('utf-8', 'replace'))
        count = int(result.stdout.strip())
        if count <= 0:
            raise ValueError('edge count must be positive')
        counts.append(count)
    except (OSError, subprocess.TimeoutExpired, ValueError, RuntimeError) as exc:
        print('graph mutation could not be measured:', exc, file=sys.stderr)
        sys.exit(2)
ratio = counts[1] / counts[0]
with open(result_path, 'w', encoding='utf-8') as result:
    result.write('  %s: %d -> %d edges, ratio %.3f (bound 3.0)\n' %
                 (result_path.rsplit('/', 1)[-1].split('.')[0], counts[0], counts[1], ratio))
sys.exit(1 if ratio > 3.0 else 0)
PY
  if [ "$rc" -eq 1 ]; then
    printf '1\n' >"$status"; return 1
  fi
  if [ "$rc" -ne 0 ]; then
    return 2
  fi
  printf '0\n' >"$status"
  return 0
}

mutation_result() {
  local label="$1" result
  result=$(cat "$WORK/$label.status" 2>/dev/null || printf '2')
  if [ "$result" != 1 ]; then
    fail "$label did not produce a detected behavioral difference (check status $result)"
  fi
}

# Return 1 only when the entry-frame behavior differs; 2 means the proof could
# not run, so a compiler failure cannot be counted as a caught mutation.
entry_chain_check() {
  local binary="$1" input="$2" output="$3"
  "$PY" - "$(native_path "$binary")" "$(native_path "$input")" "$(native_path "$output")" <<'PY'
import re, subprocess, sys
binary, source, output = sys.argv[1:]
try:
    result = subprocess.run([binary, 'run', '--verify-each', 'release', source],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
except (OSError, subprocess.TimeoutExpired) as exc:
    print('entry-chain proof unavailable:', exc, file=sys.stderr)
    sys.exit(2)
if result.returncode != 0:
    print('entry-chain optimizer failed:', result.stderr.decode('utf-8', 'replace'), file=sys.stderr)
    sys.exit(2)
try:
    lines = result.stdout.decode('utf-8').splitlines()
    with open(output, 'wb') as f:
        f.write(result.stdout)
except (OSError, UnicodeError) as exc:
    print('entry-chain output unavailable:', exc, file=sys.stderr)
    sys.exit(2)
functions = {}
name = None
for line in lines:
    if line.startswith('define '):
        match = re.search(r'@([A-Za-z_][A-Za-z0-9_.$]*)\(', line)
        name = match.group(1) if match else None
        if name:
            functions[name] = []
    elif line == '}':
        name = None
    elif name:
        functions[name].append(line)
def need(condition, reason):
    if not condition:
        print('FAIL: ' + reason, file=sys.stderr)
        sys.exit(1)
def has_call(body, target):
    return any(re.search(r'\bcall\b.*@' + re.escape(target) + r'\(', line) for line in body)
for required in ('main', '__iyi_enter', '__iyi_program', '__iyi_main', '__crystal_main', 'empty_entry', 'f'):
    need(required in functions, 'entry function @%s is missing' % required)
for caller, callee in (('main', '__iyi_enter'), ('__iyi_enter', '__iyi_program'),
                       ('__iyi_program', '__iyi_main'), ('empty_entry', '__crystal_main')):
    need(has_call(functions[caller], callee), '@%s no longer calls @%s' % (caller, callee))
top = functions['__iyi_main']
need(has_call(top, 'f'), 'the top-level non-loop call to @f was inlined')
need(not any(has_call(functions[caller], 'f') for caller in ('main', '__iyi_enter', '__iyi_program')),
     '@f moved into the entry chain')
need(not has_call(top, 'g'), 'the top-level loop call to @g was not inlined')
need(not has_call(top, 'force'), 'the alwaysinline callee was not inlined')
need(any(re.search(r'\bxor i64\b.*\b991\b', line) for line in top),
     'the alwaysinline callee body is absent')
blocks = {}
block = None
for line in top:
    match = re.match(r'^([A-Za-z_.$][A-Za-z0-9_.$]*):', line)
    if match:
        block = match.group(1)
        blocks[block] = []
    elif block:
        blocks[block].append(line)
successors = {block: [target for line in body for target in re.findall(r'label %([A-Za-z_.$][A-Za-z0-9_.$]*)', line)]
              for block, body in blocks.items()}
def cyclic(start):
    todo = list(successors[start])
    seen = set()
    while todo:
        current = todo.pop()
        if current == start:
            return True
        if current in seen:
            continue
        seen.add(current)
        todo.extend(successors.get(current, []))
    return False
need(any(cyclic(block) and any(re.search(r'\bxor i64\b.*\b777\b', line) for line in body)
         for block, body in blocks.items()), 'the inlined @g body is not inside a loop')
PY
}

entry_mutation_check() {
  local status="$WORK/ENTRY.status" rc=0
  printf '2\n' >"$status"
  if ! build_driver "$MUTANT"; then
    echo 'entry-frame mutant did not build' >&2; cat "$WORK/build.log" >&2; return 2
  fi
  entry_chain_check "$MUTANT" "$FIXTURES/release/entry_chain.ir" "$WORK/entry-mutant.ir" || rc=$?
  if [ "$rc" -eq 1 ]; then
    printf '1\n' >"$status"; return 1
  fi
  if [ "$rc" -ne 0 ]; then
    return 2
  fi
  printf '0\n' >"$status"
  return 0
}

expect_status() {
  local expected="$1" label="$2" rc=0
  shift 2
  "$@" >"$WORK/cli.out" 2>"$WORK/cli.err" || rc=$?
  if [ "$rc" -ne "$expected" ]; then
    fail "$label: expected status $expected, got $rc"; cat "$WORK/cli.err" >&2; return 1
  fi
  if [ "$expected" -ne 0 ] && ! grep -q '^iyi-opt: ' "$WORK/cli.err"; then
    fail "$label: diagnostic lacks the iyi-opt prefix"; return 1
  fi
  return 0
}

echo '== 1. build iyi-opt'
if ! build_driver "$DRV"; then
  cat "$WORK/build.log" >&2
  fail 'iyi-opt did not build'
  echo '== SOME NATIVE OPT CHECKS FAILED'
  exit 1
fi

echo '== 2. individual pass fixtures, determinism and idempotence'
for name in unreachable_block merge_chain forward_empty condbr_same_targets forwarded_arms; do fixture_check cfg-simplify "$name" changed; done
fixture_check cfg-simplify forward_blocked_by_phi_conflict keep
fixture_check cfg-simplify forwarded_arms_phi_keep keep
for name in thread_or thread_and thread_const thread_inverted thread_or_chain; do fixture_check cfg-simplify "$name" changed; done
for name in thread_shared_succ thread_two_phis thread_side_effect thread_phi_used_elsewhere thread_into_bool_phi thread_switch_edges thread_back_edge; do fixture_check cfg-simplify "$name" keep; done
# Review fixtures for the threading rules no fixture pinned: the branch's and the value's inversions, the successor's
# phi taking the test's own incoming, a predecessor with a second predecessor, a wrapper used outside the test, and
# an xor with false, which is no wrapper.
for name in thread_branch_inverted thread_value_inverted thread_succ_phi; do fixture_check cfg-simplify "$name" changed; done
for name in thread_pred_two_preds thread_wrapper_used_elsewhere thread_xor_false; do fixture_check cfg-simplify "$name" keep; done
# A test that is a loop header is no test. Threading its back edge, or an entry while another entry stays, gives the
# loop a second entry, and licm and prove skip a function with an irreducible cycle: licm still hoists after cfg-simplify.
# thread_back_edge's test is a header now; thread_self_edge keeps the self-edge refusal pinned on a test that is none.
for name in thread_loop_header thread_loop_header_entry thread_self_edge; do fixture_check cfg-simplify "$name" keep; done
fixture_check cfg-simplify,licm thread_loop_header_licm changed cfg-simplify
for name in straight_line diamond loop nested_loops uninitialized_read pointer_slot i1_slot null_uninitialized unreachable_predecessor; do fixture_check mem2reg "$name" changed; done
for name in escaping_slot volatile_slot aggregate_slot atomic_slot tls_slot stored_address unreachable_slot_use punned_default_keep; do fixture_check mem2reg "$name" keep; done
fixture_check sroa punned changed
fixture_check sroa punned_keep keep
for name in fold_int fold_icmp_signed fold_icmp_range identities trivial_phi condbr_const overflow_flag_unused fold_double power_of_two switch_const expect_const fold_cast fold_divrem fold_double_ops trivial_self_phi constant_global fold_icmp_range_open number_first constant_field; do fixture_check simplify "$name" changed; done
# The NaN of 0.0 / 0.0 is one constant whatever machine compiles, and a NaN that was there keeps its bits.
fixture_check simplify fold_nan changed
# A single's folds too, and a constant made a float of another width or of a whole number: each is the constant hosted folds.
fixture_check simplify fold_nan_single changed
fixture_check simplify review_fold_unsigned_equal changed
fixture_check simplify review_fold_xor_overlap changed
# An overflow intrinsic of two constants is its result and its flag, at every width and for both signs; one with a
# variable operand is left to the selector.
fixture_check simplify fold_overflow_const changed
fixture_check simplify fold_overflow_var_keep keep
fixture_check simplify overflow_neutral changed
fixture_check simplify overflow_neutral_keep keep
# An address of the base plus a first index of zero is the base: the integer arithmetic around a pointer reads back through one.
# A checked narrowing's range check, `x < -2^(n-1) | x > 2^(n-1) - 1`, is one compare of x with its truncation and extension.
fixture_check simplify narrow_range changed
fixture_check simplify narrow_range_other changed
# Two compares of one value with constants, joined, are one where what they let through lies in one run of numbers.
fixture_check simplify one_compare changed
fixture_check simplify one_compare_keep keep
# A size is a place counted from null, no address: what a block of that size holds folds as any number does, and what is
# read from a block asked for with a global's address is left as it is.
fixture_check simplify size_of changed
fixture_check simplify size_of_keep keep
fixture_check simplify place_behind changed
fixture_check simplify place_behind_keep keep
# An unsigned compare of a value whose own instruction bounds it (a logical shift right, an and with a constant, a zero
# extension) against a constant that settles it is that constant.
fixture_check simplify fold_bounded changed
fixture_check simplify fold_bounded_keep keep
fixture_check simplify drop_mask changed
fixture_check simplify drop_mask_keep keep
# A signed remainder by a power of two that is only compared with zero is a mask of the low bits.
fixture_check simplify remainder_zero changed
fixture_check simplify remainder_zero_keep keep
fixture_check simplify gep_zero changed
fixture_check simplify gep_nonzero_keep keep
for name in div_by_zero_keep fold_safety_keep ptrtoint_mul_keep constant_global_keep constant_field_keep; do fixture_check simplify "$name" keep; done
# Memory filled by a pointer that moves on, as the allocator clears it, is filled 32 bytes a turn first.
fixture_check idiom fill_moving changed
fixture_check idiom fill_moving_keep keep
# Loops that copy or fill one element at a time are a memcpy or a memset behind a test of the size and, for a copy, of the ranges being apart.
for name in copy_bytes copy_bytes_words copy_known copy_words copy_exit_phi copy_unsigned copy_checked copy_halves_float fill_zero_words fill_byte_value fill_uniform_half fill_ones word_run; do fixture_check idiom "$name" changed; done
# Sixteen stores of numbers, one after the other, are one copy of a constant; fewer, a gap, a load between them or a
# volatile one leave them as they are.
fixture_check idiom constant_run changed
fixture_check idiom constant_run_keep keep
# The run copied where another rule of the pass has asked who uses what, and one behind asks again.
fixture_check idiom constant_run_uses changed
# The bytes of a word stored one after the other are one store; with a gap, out of their order, a read between them, a volatile one
# or too few of them they stay. Two words that share a byte are each read whole.
fixture_check idiom store_bytes changed
fixture_check idiom store_bytes_keep keep
fixture_check idiom shared_bytes changed
for name in copy_volatile_keep copy_atomic_keep copy_pointer_keep copy_step_keep copy_start_keep copy_checked_keep copy_call_keep copy_index_used_keep copy_second_store_keep copy_in_memmove_keep fill_nonuniform_keep fill_variable_keep word_run_keep; do fixture_check idiom "$name" keep; done
fixture_check entry constant changed
fixture_check entry keep keep
fixture_check entry headed changed
fixture_check entry headed_keep keep
fixture_check release entry_after_escape changed
for name in dead_arith dead_phi_cycle dead_plain_load; do fixture_check dce "$name" changed; done
for name in keep_store keep_call keep_volatile_load keep_marking_load_used keep_call_unreachable keep_atomic; do fixture_check dce "$name" keep; done
for name in fields mixed_union single_union memset memcpy whole; do fixture_check sroa "$name" changed; done
for name in escaping dynamic volatile volatile_memset; do fixture_check sroa "$name" keep; done
# A slot is split into 1,024 scalars at most: an array of millions split an element at a time took a kilobyte an element of
# the compiler's memory. An array past that is not walked at all, one of elements of no size among them.
fixture_check sroa split_most changed
for name in split_past_keep split_nested_keep split_empty_keep; do fixture_check sroa "$name" keep; done
# The front end writes the length of a zeroed or copied slot as `ptrtoint (getelementptr (T, ptr null, i32 1))`, which
# no pass folds to a number: SROA reads it as the size of T. Only a length of exactly the slot's bytes, from a null
# base, covers the slot; padding, a pointer field and a different type of the same size keep working.
for name in memset_sizeof memset_sizeof_padding memset_sizeof_pointer memcpy_sizeof; do fixture_check sroa "$name" changed; done
# The front end clears the padding of a struct it builds with byte, half and word stores at odd offsets; stores whole inside
# the padding are dead for the slot, any other access through such an address keeps the slot.
fixture_check sroa padding_stores changed
for name in padding_into_field padding_into_next padding_past_end padding_loaded padding_escaped padding_dynamic padding_volatile padding_other_unit; do fixture_check sroa "$name" keep; done
for name in memset_sizeof_double memset_sizeof_short memset_sizeof_based memset_sizeof_volatile memset_sizeof_fill memset_sizeof_escaping memset_sizeof_union memcpy_sizeof_outside memcpy_sizeof_type memcpy_sizeof_volatile; do fixture_check sroa "$name" keep; done
for name in leaf_two returns bottom_up top_level runtime_marking only_caller_large mid_callee; do fixture_check inline "$name" changed; done
for name in tls_keep always_runtime_keep; do fixture_check inline "$name" keep; done
fixture_check release budget_cold_init changed inline
fixture_check inline cold_edge_scc changed
fixture_check inline settled_argument changed
fixture_check inline settled_argument_keep keep
fixture_check inline cold_site changed
for name in straight_site_midsize_keep loop_site_large_keep; do fixture_check inline "$name" keep; done
# A recursive callee is copied once per run, so a second run may copy it again: these check the golden and
# determinism, not idempotence. guards keeps its other refusals; only its recursive callee is copied now (R1 part 3).
unroll_fixture_check() {
  local pass="$1" name="$2" folder="$3" file expected
  file="$FIXTURES/$folder/$name.ir"
  expected="$FIXTURES/$folder/$name.out.ir"
  if [ ! -f "$file" ] || [ ! -f "$expected" ]; then fail "missing unrolled fixture $folder/$name"; return; fi
  if ! "$DRV" print "$(native_path "$expected")" >"$WORK/unroll-expected.ir" 2>"$WORK/unroll.err"; then
    fail "cannot parse golden $folder/$name"; cat "$WORK/unroll.err" >&2; return
  fi
  if ! "$DRV" run --verify-each "$pass" "$(native_path "$file")" >"$WORK/unroll-actual.ir" 2>"$WORK/unroll.err"; then
    fail "$pass/$name failed to run or verify"; cat "$WORK/unroll.err" >&2; return
  fi
  if ! cmp -s "$WORK/unroll-expected.ir" "$WORK/unroll-actual.ir"; then
    fail "$pass/$name differs from its golden"
    diff -u "$WORK/unroll-expected.ir" "$WORK/unroll-actual.ir" >&2 || true
    return
  fi
  if ! "$DRV" run --verify-each "$pass" "$(native_path "$file")" >"$WORK/unroll-again.ir" 2>"$WORK/unroll.err"; then
    fail "$pass/$name determinism run failed"; cat "$WORK/unroll.err" >&2; return
  fi
  if ! cmp -s "$WORK/unroll-actual.ir" "$WORK/unroll-again.ir"; then
    fail "$pass/$name is nondeterministic"; return
  fi
  echo "  ok: $pass/$name"
}
# A callee of a few instructions is copied everywhere: the module is out of budget after a few copies.
fixture_check inline trivial_callee changed
unroll_fixture_check inline recursive_outside inline
unroll_fixture_check inline guards inline
# The budget is the module's size after each function settles: two callers take the callee and the next two are
# refused. A second run starts from a larger module and a larger budget, so this checks the golden and determinism.
unroll_fixture_check inline budget_settled_across_callers inline
# What a function whose every call has its copy took is room for others, and a callee cheaper than its call needs none; the
# steps of an address and the casts of a number cost nothing.
unroll_fixture_check inline budget_gone inline
unroll_fixture_check inline free_steps inline
unroll_fixture_check inline long_raise inline
# A call inside a loop takes a callee up to the loop limit, which two calls outside one do not.
unroll_fixture_check inline loop_site_midsize inline
# The same with the call two blocks away from the back-edge.
unroll_fixture_check inline loop_site_deep inline
# Larger callees have a sixth of the budget: two of three calls in a loop are copied.
unroll_fixture_check inline loop_site_large inline
# A call in a loop that hands a struct by value takes a callee by its fields over the loop limit, and the one caller in a loop
# takes a callee it hands a struct at twice that size.
unroll_fixture_check inline loop_site_handed inline
unroll_fixture_check inline loop_site_moved inline
unroll_fixture_check inline loop_site_moved_far inline
# A struct handed by value takes a callee by its fields over the usual size in any call.
unroll_fixture_check inline call_site_handed inline
# None of that in a function that leads back to itself or calls through a pointer, nor of a function that took such a copy.
unroll_fixture_check inline loop_site_recursive inline
# A function that only makes one call takes the callee in place of it.
unroll_fixture_check inline wrapper inline
# One that is the only caller of what leads back to it takes it, where it calls it on every run.
unroll_fixture_check inline only_caller inline
fixture_check deadfn roots changed
fixture_check deadfn global_keep keep
# A function named only by an expression or an array inside another constant is still named.
fixture_check deadfn nested_constant_keep keep
# A function called only from a raise path is still called.
fixture_check deadfn raise_path_callee keep
fixture_check deadfn asm_keep keep
fixture_check deadfn asm_names changed
fixture_check deadfn asm_dotted keep
# A parameter every call passes one constant for, a tag a way in gives as a constant, an index counted from the end, a check known
# behind an update, a loop's test made ahead of it, a copy of all of an array, and the words of a union.
fixture_check fixed-params one changed
fixture_check fixed-params unread changed
fixture_check fixed-params keep keep
fixture_check fixed-params wide_keep keep
fixture_check fixed-params memory_routine keep
fixture_check cfg-simplify tags changed
fixture_check cfg-simplify tags_keep keep
fixture_check ifconv wrap changed
fixture_check ifconv wrap_keep keep
fixture_check prove round_trip changed
fixture_check prove derived changed
fixture_check prove recurring changed
fixture_check divide known changed
fixture_check divide keep keep
fixture_check licm guard changed
fixture_check licm guard_keep keep
fixture_check licm float_constants changed
fixture_check thread run changed
fixture_check thread run_keep keep
fixture_check thread run_twice changed
fixture_check thread run_phi changed
fixture_check thread run_after_copy changed
# A second run finds the middle test, whose sides are no copies to it, and copies that one too.
unroll_fixture_check thread run_behind_copy thread
fixture_check simplify words changed
fixture_check simplify small_forms changed
fixture_check simplify reciprocal changed
fixture_check simplify reciprocal_keep keep
fixture_check simplify float_neutral changed
fixture_check simplify float_neutral_keep keep
fixture_check sroa aggregate_phi changed
fixture_check sroa union_words changed
fixture_check sroa area_word changed
fixture_check sroa words_wasm32 changed
fixture_check sroa slot_phi_written changed
fixture_check sroa slot_phi_offset changed
fixture_check sroa slot_phi_offset_written keep
fixture_check sroa slot_phi_invoke keep

echo '== 2e. inliner chain decisions and callee cache invalidation'
if ! "$PY" - "$(native_path "$DRV")" "$(native_path "$WORK")" <<'PY'
import os, subprocess, sys
binary, work = sys.argv[1:]
root = os.path.join(work, 's6p-fixtures')
os.makedirs(os.path.join(root, 'inline'), exist_ok=True)
os.makedirs(os.path.join(root, 'release'), exist_ok=True)
layout = ('target triple = "aarch64-apple-darwin"\n'
          'target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')

def execute(command, path):
    try:
        result = subprocess.run([binary] + command + [path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError('%s could not run: %s' % (path, exc))
    if result.returncode != 0:
        raise RuntimeError('%s failed (%d): %s' % (path, result.returncode, result.stderr.decode('utf-8', 'replace')))
    return result.stdout

def dispatch(name, count, cycle, expected_calls):
    path = os.path.join(root, 'inline', name + '.ir')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "dispatch"\n' + layout)
        f.write('declare external void @sink()\ndefine internal void @leaf() {\nentry:\n  call void () @sink()\n  ret void\n}\n')
        f.write('define external void @caller(i1 %c) {\nentry:\n  br label %c0\n')
        for i in range(count):
            target = ('c%d' % (i + 1)) if i + 1 < count else ('c0' if cycle else 'end')
            f.write('c%d:\n  br i1 %%c, label %%arm%d, label %%%s\n' % (i, i, target))
        for i in range(count):
            f.write('arm%d:\n  call void () @leaf()\n  br label %%join\n' % i)
        f.write('end:\n  unreachable\njoin:\n  ret void\n}\n')
        f.write('define external i64 @padding(i64 %x) {\nentry:\n')
        for i in range(100):
            f.write('  %%p%d = add i64 %%x, %d\n' % (i, i))
        f.write('  ret i64 %x\n}\n')
    output = execute(['run', '--verify-each', 'inline'], path)
    found = output.count(b'call void () @leaf()')
    if found != expected_calls:
        raise RuntimeError('%s retained %d leaf calls, expected %d' % (name, found, expected_calls))
    print('  ok: %s' % name)

# A caller past the size at which it takes no other callee still takes a comparison or a field read.
def full_caller():
    path = os.path.join(root, 'inline', 'full_caller.ir')
    expected = os.path.join(root, 'inline', 'full_caller.out.ir')
    adds = ''.join('  %%a%d = add i64 %%a%d, %%x\n' % (i + 1, i) for i in range(3000))
    head = '; iyi-ir 1\nsource_filename = "full-caller"\n' + layout
    field = ('define internal i64 @field(ptr %p) {\nentry:\n  %g = getelementptr i64, ptr %p, i64 1\n'
             '  %v = load i64, ptr %g, align 8\n  ret i64 %v\n}\n')
    caller = 'define external i64 @full(ptr %p, i64 %x) {\nentry:\n  %a0 = add i64 %x, 1\n' + adds
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(head + field + caller + '  %c = call i64 (ptr) @field(ptr %p)\n  %s = add i64 %a3000, %c\n  ret i64 %s\n}\n')
    with open(expected, 'w', encoding='utf-8', newline='\n') as f:
        f.write(head + field + caller + '  br label %entry1\nentry1:\n  %0 = getelementptr i64, ptr %p, i64 1\n'
                '  %1 = load i64, ptr %0, align 8\n  br label %inline.cont\ninline.cont:\n'
                '  %2 = phi i64 [ %1, label %entry1 ]\n  %s = add i64 %a3000, %2\n  ret i64 %s\n}\n')
    if execute(['run', '--verify-each', 'inline'], path) != execute(['print'], expected):
        raise RuntimeError('a field read was kept out of a caller of 3,000 instructions')
    print('  ok: full_caller')

def cache_cleanup():
    path = os.path.join(root, 'release', 'cache_cleanup.ir')
    expected = os.path.join(root, 'release', 'cache_cleanup.out.ir')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('''; iyi-ir 1
source_filename = "cache-cleanup"
'''+layout+'''declare external void @sink()
define external i64 @early(i1 %c, i64 %x) {
entry:
  call void () @sink()
  %chosen = select i1 %c, ptr @callee, ptr @callee
  %r = call i64 (i64) %chosen(i64 %x)
  ret i64 %r
}
define internal i64 @callee(i64 %x) {
entry:
  br i1 true, label %good, label %cold
good:
  %s0 = mul i64 %x, %x
  %s1 = xor i64 %s0, %x
  %s2 = mul i64 %s1, %x
  %s3 = xor i64 %s2, %s0
  ret i64 %s3
cold:
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  call void () @sink()
  ret i64 %x
}
define external i64 @late(i64 %x) {
entry:
  %a = call i64 (i64) @callee(i64 %x)
  %b = call i64 (i64) @callee(i64 %a)
  ret i64 %b
}
define external i64 @padding(i64 %x) {
entry:
''')
        for i in range(100):
            f.write('  %%p%d = add i64 %%x, %d\n' % (i, i))
        f.write('  ret i64 %x\n}\n')
    with open(expected, 'w', encoding='utf-8', newline='\n') as f:
        f.write('''; iyi-ir 1
source_filename = "cache-cleanup"
'''+layout+'''declare external void @sink()
define external i64 @early(i1 %c, i64 %x) {
entry:
  call void () @sink()
  %r = call i64 (i64) @callee(i64 %x)
  ret i64 %r
}
define internal i64 @callee(i64 %x) {
entry:
  %s0 = mul i64 %x, %x
  %s1 = xor i64 %s0, %x
  %s2 = mul i64 %s1, %x
  %s3 = xor i64 %s2, %s0
  ret i64 %s3
}
define external i64 @late(i64 %x) {
entry:
  %0 = mul i64 %x, %x
  %1 = xor i64 %0, %x
  %2 = mul i64 %1, %x
  %3 = xor i64 %2, %0
  %4 = mul i64 %3, %3
  %5 = xor i64 %4, %3
  %6 = mul i64 %5, %3
  %7 = xor i64 %6, %4
  ret i64 %7
}
define external i64 @padding(i64 %x) {
entry:
  ret i64 %x
}
''')
    actual = execute(['run', '--verify-each', 'release'], path)
    golden = execute(['print'], expected)
    if actual != golden:
        raise RuntimeError('callee cost was not invalidated after its cleanup')
    print('  ok: cache_cleanup')

try:
    dispatch('dispatch4', 4, False, 0)
    dispatch('dispatch5', 5, False, 5)
    dispatch('dispatch_cycle', 5, True, 0)
    cache_cleanup()
    full_caller()
except RuntimeError as exc:
    print(str(exc), file=sys.stderr)
    sys.exit(1)
PY
then
  fail 'inliner chain or cache regression check failed'
fi

echo '== 2a. common subexpression elimination'
for file in "$FIXTURES/cse/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/cse/$name.out.ir" ]; then fixture_check cse "$name" changed; else fixture_check cse "$name" keep; fi
  fixture_stats cse "$file"
done
# R2: precise marking roots and the dead zeroing memset. Two fixtures change, two keep, pinned here by name.
for name in string_literal_loads memset_dead; do fixture_check cse "$name" changed; done
for name in marking_flag_kept memset_live; do fixture_check cse "$name" keep; done
# R5: the marking-root rule holds only while the flag's address stays in the function naming it. In a module where the
# address is stored to memory, held in a global's initializer or passed to a call, every load through a pointer that
# may be the flag stays; in one where it stays put, they merge.
for name in marking_address_stored_keep marking_address_initializer_keep marking_address_param_keep; do fixture_check cse "$name" keep; done
fixture_check cse marking_contained changed

echo '== 2b. range proof'
for file in "$FIXTURES/prove/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/prove/$name.out.ir" ]; then fixture_check prove "$name" changed; else fixture_check prove "$name" keep; fi
  fixture_stats prove "$file"
done
# R5 (range proof): each rule's changed and keep fixture, pinned by name. The loop above also runs them.
for name in induction_start induction_start_negative srem_urem nsw_add repeat_flag repeat_cmp range_arith extended_pair full_array extended_number shifted byte_run; do fixture_check prove "$name" changed; done
for name in extended_pair_keep full_array_keep srem_keep sdiv_divisor_keep nsw_keep leaf_unchecked_keep wrap_add_keep trunc_unknown_div_keep entry_checked_keep induction_min_step_keep extended_number_keep shifted_keep byte_run_keep; do fixture_check prove "$name" keep; done

echo '== 2b-rt. range proof: runtime negatives, hosted and native at release'
case "$HOST_ID" in
  darwin-arm64) NATIVE_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) NATIVE_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) NATIVE_TARGET=x86_64-pc-windows-msvc ;;
  *) fail "the native back end has no target for $HOST_ID"; exit 1 ;;
esac
if ./bin/iyi build -o "$(native_path "$WORK/compile_native$EXE")" src/compiler/tools/compile_native.iyi >"$WORK/rt-tool.build.log" 2>&1; then
  "$PY" - "$(native_path "$WORK")" "$(native_path "$FIXTURES/prove/runtime")" "$(native_path "$WORK/compile_native$EXE")" "$EXE" "$NATIVE_TARGET" <<'PY' || fail 'range proof runtime negatives disagree with the hosted build'
import os, subprocess, sys
work, runtime, tool, exe, target = sys.argv[1:]
# The hosted and native builds, both at release, must agree on exit status, stdout and the first line of stderr.
# The expected status is 1 where a check must really fire: an index below -len, and an overflow.
programs = [('rem_div', 0), ('min_rem', 0), ('induction_index', 1), ('overflow_flag', 1), ('host_target', 0)]
bad = 0
for name, expected in programs:
    source = os.path.join(runtime, name + '.iyi')
    hosted = os.path.join(work, 'rt-hosted-' + name + exe)
    native = os.path.join(work, 'rt-native-' + name + exe)
    for args in (['sh', './bin/iyi', 'build', '--release', '-o', hosted, source],
                 [tool, source, '-o', native, '--pipeline', 'typed', '--prelude', '--release', '--target', target]):
        built = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=600)
        if built.returncode != 0:
            print('  build failed:', ' '.join(args), file=sys.stderr)
            sys.exit(1)
    results = []
    for binary in (hosted, native):
        ran = subprocess.run([binary], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
        results.append((ran.returncode, ran.stdout, ran.stderr.decode('utf-8', 'replace').splitlines()[:1]))
    if results[0] != results[1] or results[0][0] != expected:
        bad += 1
        print('  runtime mismatch in', name, results, file=sys.stderr)
    else:
        print('  ok: runtime', name, 'status', expected)
if bad:
    sys.exit(1)
PY
else
  fail 'the compile_native tool did not build for the range proof runtime checks'
  cat "$WORK/rt-tool.build.log" >&2
fi

echo '== 2b2. switch formation and the constant switch'
for file in "$FIXTURES/switch/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/switch/$name.out.ir" ]; then fixture_check switch "$name" changed; else fixture_check switch "$name" keep; fi
  fixture_stats switch "$file"
done

echo '== 2b1. checked conditional arithmetic'
fixture_check ifconv checked changed
fixture_check ifconv bit_test changed
fixture_check ifconv callee changed
fixture_check ifconv choice changed
fixture_check ifconv choice_keep keep
fixture_check ifconv range changed
fixture_check ifconv range_keep keep
# Two ways that end in the same store are one, with the number chosen.
fixture_check ifconv same_store changed
fixture_check ifconv same_store_keep keep
fixture_check ifconv unreachable keep
fixture_check ifconv entry keep
fixture_check ifconv profitability keep
fixture_check ifconv shape keep
if ./bin/iyi build -o "$(native_path "$WORK/ifconv-compiler$EXE")" src/compiler/tools/compile_native.iyi >"$WORK/ifconv-build.log" 2>&1 &&
   "$WORK/ifconv-compiler$EXE" "$(native_path "$FIXTURES/ifconv/overflow.iyi")" -o "$(native_path "$WORK/ifconv-overflow$EXE")" --pipeline typed --prelude --release --target "$NATIVE_TARGET" >>"$WORK/ifconv-build.log" 2>&1; then
  if ! "$WORK/ifconv-overflow$EXE" >"$WORK/ifconv-output" 2>"$WORK/ifconv-error" ||
     [ "$(tr -d '\r' <"$WORK/ifconv-output")" != "$(printf '9223372036854775807\n-9223372036854775808')" ]; then
    fail 'ifconv: untaken overflow changed the result'
  fi
  "$WORK/ifconv-overflow$EXE" taken >"$WORK/ifconv-output" 2>&1
  rc=$?
  if [ "$rc" -ne 1 ] || ! grep -Fq 'iyi: panic: arithmetic overflow' "$WORK/ifconv-output"; then
    fail 'ifconv: taken increment did not report overflow'
  fi
  "$WORK/ifconv-overflow$EXE" taken decrement >"$WORK/ifconv-output" 2>&1
  rc=$?
  if [ "$rc" -ne 1 ] || ! grep -Fq 'iyi: panic: arithmetic overflow' "$WORK/ifconv-output"; then
    fail 'ifconv: taken decrement did not report overflow'
  fi
else
  cat "$WORK/ifconv-build.log" >&2
  fail 'ifconv overflow fixture did not build'
fi

echo '== 2b3. allocas that share a frame slot'
for file in "$FIXTURES/stack-share/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/stack-share/$name.out.ir" ]; then fixture_check stack-share "$name" changed; else fixture_check stack-share "$name" keep; fi
  fixture_stats stack-share "$file"
done
# Whatever a function does with its slots, its answer is the one it has without the pass.
"$PY" "$(native_path "$REPO/bench/lib/stack_share_flow.py")" "$(native_path "$DRV")" 0 2000 || fail 'stack-share: a function answers otherwise with shared slots'

echo '== 2c. loop-invariant code motion'
for file in "$FIXTURES/licm/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/licm/$name.out.ir" ]; then fixture_check licm "$name" changed; else fixture_check licm "$name" keep; fi
  fixture_stats licm "$file"
done

echo '== 2d. block layout'
for file in "$FIXTURES/layout/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/layout/$name.out.ir" ]; then fixture_check layout "$name" changed; else fixture_check layout "$name" keep; fi
  fixture_stats layout "$file"
done
fixture_stats simplify "$FIXTURES/simplify/constant_global.ir"
fixture_stats simplify "$FIXTURES/simplify/constant_global_keep.ir"


echo '== 2d2. checks out of counted loops, packed loops, and what only a raise reads'
for pass in bounds pack sink reduce pool tables unroll reload; do
  for file in "$FIXTURES/$pass/"*.ir; do
    case "$file" in *.out.ir) continue ;; esac
    name=$(basename "$file" .ir)
    if [ -f "$FIXTURES/$pass/$name.out.ir" ]; then fixture_check "$pass" "$name" changed; else fixture_check "$pass" "$name" keep; fi
    fixture_stats "$pass" "$file"
  done
done

echo '== 2g. allocation escape'
for file in "$FIXTURES/escape/"*.ir; do
  case "$file" in *.out.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/escape/$name.out.ir" ]; then fixture_check escape "$name" changed; else fixture_check escape "$name" keep; fi
  fixture_stats escape "$file"
done

echo '== 2h. write barriers'
for file in "$FIXTURES/barrier/"*.ir; do
  case "$file" in *.out.ir|*/stack_mode_heap_keep.ir) continue ;; esac
  name=$(basename "$file" .ir)
  if [ -f "$FIXTURES/barrier/$name.out.ir" ]; then fixture_check barrier "$name" changed; else fixture_check barrier "$name" keep; fi
  fixture_stats barrier "$file"
done
fixture_check barrier-stack stack_mode_heap_keep keep barrier
fixture_check barrier-call one_slot changed
fixture_check barrier-call two_words_keep keep
for pass in escape barrier barrier-stack; do
  fixture_check "$pass" partition_asm_keep keep release
done

echo '== 2i. recursion made loops'
fixture_check tailrec depth keep
fixture_check tailrec frames changed
fixture_check tailrec loops changed
fixture_check tailrec kept keep
fixture_check tailrec tested changed
fixture_check tailjump jumps changed
fixture_check tailjump kept keep
if [ -x "$WORK/compile_native$EXE" ]; then
  "$PY" "$(native_path "$REPO/bench/native_tailrec_flow.py")" "$(native_path "$WORK/compile_native$EXE")" "$NATIVE_TARGET" 0 400 || fail 'a function made a loop is not the function'
fi

echo '== 3. default pipeline fixtures, determinism and idempotence'
echo '== 3a. preserve entry frames across release rounds'
if entry_chain_check "$DRV" "$FIXTURES/release/entry_chain.ir" "$WORK/entry-first.ir" && \
   entry_chain_check "$DRV" "$FIXTURES/release/entry_chain.ir" "$WORK/entry-second.ir" && \
   cmp -s "$WORK/entry-first.ir" "$WORK/entry-second.ir" && \
   entry_chain_check "$DRV" "$WORK/entry-first.ir" "$WORK/entry-again.ir" && \
   cmp -s "$WORK/entry-first.ir" "$WORK/entry-again.ir"; then
  echo '  ok: entry-chain semantics, determinism and idempotence'
else
  fail 'entry-chain release semantics, determinism or idempotence failed'
fi
fixture_check default locals_loop changed
fixture_check release full changed
fixture_check release scalar_slot changed
fixture_check release frame_cap changed
fixture_check release returns_twice changed
fixture_check release nested_objects changed
# A struct built on the stack with its write barriers left in the front end's shape is scalar-replaced once the stack barrier
# pass has taken them away, in a function the escape pass did not rewrite.
fixture_check release barrier_sroa changed
fixture_check thread known changed
fixture_check thread known_keep keep
# A bounds check in a loop falls to the test before the loop once its read of the size has left the loop.
fixture_check release late_prove changed
if ! "$DRV" print "$(native_path "$FIXTURES/layout/invariant_arith_release.out.ir")" >"$WORK/licm-release-expected.ir" 2>"$WORK/licm-release.err" || \
   ! "$DRV" run --verify-each release "$(native_path "$FIXTURES/licm/invariant_arith.ir")" >"$WORK/licm-release-actual.ir" 2>"$WORK/licm-release.err" || \
   ! cmp -s "$WORK/licm-release-expected.ir" "$WORK/licm-release-actual.ir"; then
  fail 'release tier did not hoist live invariant arithmetic'
  diff -u "$WORK/licm-release-expected.ir" "$WORK/licm-release-actual.ir" >&2 || true
else
  echo '  ok: release/live invariant arithmetic'
fi

echo '== 3b. random control flow, before and after a pass'
for passes in thread ifconv release; do
  "$PY" "$(native_path "$REPO/bench/native_opt_flow.py")" "$(native_path "$DRV")" "$passes" 0 3000 || fail "$passes changed what a function does"
done

echo '== 4. CLI contract'
printf 'cfg-simplify\tdefault,release\nmem2reg\tdefault,release\nsimplify\tdefault,release\ndce\tdefault,release\nsroa\trelease\ninline\trelease\ndeadfn\trelease\ncse\trelease\nprove\trelease\nifconv\trelease\nlicm\trelease\nlayout\trelease\nescape\trelease\nbarrier\trelease\nbarrier-stack\trelease\nswitch\trelease\nidiom\trelease\nstack-share\trelease\nentry\trelease\nthread\trelease\ndivide\trelease\nfixed-params\trelease\nbounds\trelease\npack\trelease\nsink\trelease\nreduce\trelease\npool\trelease\nunroll\trelease\nreload\trelease\ntailrec\trelease\ntailjump\trelease\nbarrier-call\trelease\n' >"$WORK/passes.expected"
if ! "$DRV" passes >"$WORK/passes.actual" 2>"$WORK/cli.err" || ! cmp -s "$WORK/passes.expected" "$WORK/passes.actual"; then
  fail 'passes did not list the expected names and tiers'
fi
expect_status 2 'missing arguments' "$DRV" run || true
expect_status 2 'extra arguments' "$DRV" passes extra || true
expect_status 2 'unknown pass' "$DRV" run nosuch "$(native_path "$FIXTURES/dce/keep_store.ir")" || true
expect_status 2 'empty pass name' "$DRV" run 'dce,,simplify' "$(native_path "$FIXTURES/dce/keep_store.ir")" || true
expect_status 2 'unreadable input' "$DRV" print "$(native_path "$WORK/no-such-file.ir")" || true
expect_status 2 'directory input' "$DRV" print "$(native_path "$WORK")" || true
printf 'not ir\n' >"$WORK/invalid.ir"
expect_status 2 'invalid IR text' "$DRV" run dce "$(native_path "$WORK/invalid.ir")" || true
BAD="$(native_path "$REPO/bench/fixtures/ir/bad/types.ir")"
expect_status 2 'input verification' "$DRV" run dce "$BAD" || true
expect_status 2 'mutually exclusive verification flags' "$DRV" run --verify-each --no-verify dce "$BAD" || true
expect_status 0 'no-verify skips input verification' "$DRV" run --no-verify dce "$BAD" || true
expect_status 0 'stats skips input verification' "$DRV" stats dce "$BAD" || true
expect_status 0 'print parses without verification' "$DRV" print "$BAD" || true
cat >"$WORK/invalid-after-change.ir" <<'IR'
; iyi-ir 1
source_filename = "invalid-after-change"
target triple = "aarch64-apple-darwin"
target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"
define internal i32 @bad() {
entry:
  %dead = add i32 1, 2
  ret i64 0
}
IR
BAD_CHANGED="$(native_path "$WORK/invalid-after-change.ir")"
expect_status 2 'changed invalid input verifies normally' "$DRV" run dce "$BAD_CHANGED" || true
expect_status 0 'no-verify overrides verifier environment' env IYI_VERIFY_PASSES=1 "$DRV" run --no-verify dce "$BAD_CHANGED" || true
expect_status 0 'stats overrides verifier environment' env IYI_VERIFY_PASSES=1 "$DRV" stats dce "$BAD_CHANGED" || true
if ! "$DRV" run simplify "$(native_path "$FIXTURES/simplify/fold_int.ir")" >"$WORK/once.ir" 2>"$WORK/cli.err" || \
   ! "$DRV" run simplify,simplify "$(native_path "$FIXTURES/simplify/fold_int.ir")" >"$WORK/repeated.ir" 2>"$WORK/cli.err" || \
   ! cmp -s "$WORK/once.ir" "$WORK/repeated.ir"; then
  fail 'repeated pass names did not run correctly'
fi
printf 'straight_line\t5\t2\t1\t1\n' >"$WORK/stats.expected"
if ! "$DRV" stats mem2reg "$(native_path "$FIXTURES/mem2reg/straight_line.ir")" >"$WORK/stats.actual" 2>"$WORK/cli.err" || \
   ! cmp -s "$WORK/stats.expected" "$WORK/stats.actual"; then
  fail 'stats did not report instruction and block counts'; cat "$WORK/cli.err" >&2
fi
if ! IYI_TIME_PASSES=1 "$DRV" run mem2reg "$(native_path "$FIXTURES/mem2reg/straight_line.ir")" >"$WORK/timed.ir" 2>"$WORK/timed.err" || \
   ! grep -q "$(printf '^opt-time\tmem2reg\t')" "$WORK/timed.err"; then
  fail 'IYI_TIME_PASSES did not report the pass timing'
fi
if ! IYI_TIME_PASSES=1 "$DRV" run --no-verify mem2reg "$(native_path "$FIXTURES/mem2reg/straight_line.ir")" >"$WORK/timed.ir" 2>"$WORK/timed.err" || \
   ! grep -q "$(printf '^opt-time\tmem2reg\t')" "$WORK/timed.err"; then
  fail 'no-verify did not retain IYI_TIME_PASSES'
fi

echo '== 4b. alwaysinline overrides growth limits'
if ! "$PY" - "$(native_path "$DRV")" "$(native_path "$WORK")" <<'PY'
import os, subprocess, sys
binary, work = sys.argv[1:]
header = ('; iyi-ir 1\nsource_filename = "inline-budgets"\n'
          'target triple = "aarch64-apple-darwin"\n'
          'target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
def check(name, required_work, caller_work):
    path = os.path.join(work, name + '.ir')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(header)
        f.write('define external i64 @required(i64 %x) [alwaysinline] {\nentry:\n')
        value = '%x'
        for i in range(required_work):
            f.write('  %%r%d = add i64 %s, 1\n' % (i, value))
            value = '%%r%d' % i
        f.write('  ret i64 %s\n}\n' % value)
        # As dear as a call: what is cheaper than one is always copied.
        f.write('define internal i64 @ordinary(i64 %x) {\nentry:\n')
        value = '%x'
        for i in range(10):
            f.write('  %%o%d = mul i64 %s, 3\n' % (i, value))
            value = '%%o%d' % i
        f.write('  ret i64 %s\n}\n' % value)
        f.write('define external i64 @caller(i64 %x) {\nentry:\n')
        f.write('  %forced = call i64 (i64) @required(i64 %x)\n')
        f.write('  %kept = call i64 (i64) @ordinary(i64 %forced)\n')
        value = '%kept'
        for i in range(caller_work):
            f.write('  %%v%d = add i64 %s, 1\n' % (i, value))
            value = '%%v%d' % i
        f.write('  ret i64 %s\n}\n' % value)
    try:
        result = subprocess.run([binary, 'run', '--verify-each', 'inline', path],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError('%s could not run: %s' % (name, exc))
    if result.returncode != 0:
        raise RuntimeError('%s failed (%d): %s' %
                           (name, result.returncode, result.stderr.decode('utf-8', 'replace')))
    output = result.stdout.decode('utf-8')
    if 'call i64 (i64) @required(' in output or 'call i64 (i64) @ordinary(' not in output:
        raise RuntimeError('%s did not inline the required call and retain the ordinary call' % name)
    print('  ok: %s' % name)
try:
    check('caller-over-3000', 0, 3001)
    check('mandatory-growth-exhausts-module-budget', 9, 0)
except RuntimeError as exc:
    print(str(exc), file=sys.stderr)
    sys.exit(1)
PY
then
  fail 'alwaysinline growth contract failed'
fi

echo '== 4c. optimized programs run equal to the programs as written'
# Every check above compares IR. This one runs code, on the one host whose native backend this gate can link and run
# without the darwin toolchain: each native_cg fixture the x86_64 backend compiles and 24 generated programs
# (bench/native_amd64_gen.py) are compiled as written and after the default and the release tier, linked by cc with
# the fixtures' stand-in runtime, and must print the same bytes and exit with the same status.
# optimized_runs_check DRIVER: 0 every run equal, 1 a run differs or an optimized program no longer compiles, 2 the
# check could not run.
CGDRV="$WORK/native_cg$EXE"
optimized_runs_check() {
  "$PY" - "$(native_path "$1")" "$(native_path "$CGDRV")" "$(native_path "$WORK/e2e")" \
    "$(native_path "$REPO/bench/fixtures/native_cg")" "$(native_path "$REPO/bench/native_amd64_gen.py")" <<'PY'
import glob, os, re, subprocess, sys
opt, cg, work, fixtures, generator = sys.argv[1:]
TRIPLE = 'target triple = "x86_64-unknown-linux-gnu"\n'
LAYOUT = 'target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"\n'
SEEDS = [1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233, 377, 610, 987, 1597, 2584, 4181, 6765, 10946, 17711, 28657, 46368, 75025]

class Unavailable(Exception):
    pass

def call(command, timeout=120):
    try:
        return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Unavailable('%s: %s' % (os.path.basename(command[0]), exc))

# What the program at `ir` prints and exits with, or None when the backend writes no object for it.
def observed(ir, stem):
    obj = stem + '.o'
    if os.path.exists(obj):
        os.remove(obj)
    if call([cg, 'obj', ir, obj]).returncode != 0 or not os.path.exists(obj):
        return None
    linked = call(['cc', obj, runtime, '-o', stem + '.bin', '-lpthread'])
    if linked.returncode != 0:
        raise Unavailable('cc does not link %s: %s' % (os.path.basename(obj), linked.stderr.decode('utf-8', 'replace')[-300:]))
    try:
        ran = subprocess.run([stem + '.bin'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
    except subprocess.TimeoutExpired:
        return (b'', 'timeout')
    except OSError as exc:
        raise Unavailable('%s: %s' % (os.path.basename(stem), exc))
    return (ran.stdout, ran.returncode)

try:
    os.makedirs(work, exist_ok=True)
    runtime = os.path.join(work, 'rt_stub.o')
    built = call(['cc', '-c', os.path.join(fixtures, 'rt_stub.c'), '-o', runtime])
    if built.returncode != 0:
        raise Unavailable('cc does not compile rt_stub.c')
    programs = []
    for path in sorted(glob.glob(os.path.join(fixtures, '*.ir'))):
        name = os.path.basename(path)[:-3]
        with open(path, encoding='utf-8') as f:
            lines = f.readlines()
        lines = [TRIPLE if l.startswith('target triple = ') else LAYOUT if l.startswith('target datalayout = ') else l for l in lines]
        target = os.path.join(work, name + '.ir')
        with open(target, 'w', encoding='utf-8', newline='\n') as f:
            f.writelines(lines)
        programs.append((name, target, name == 'escape_reentry'))
    for seed in SEEDS:
        target = os.path.join(work, 'g%d.ir' % seed)
        if call([sys.executable, generator, str(seed), target, os.path.join(work, 'g%d.expected' % seed)]).returncode != 0:
            raise Unavailable('the generator failed for seed %d' % seed)
        programs.append(('g%d' % seed, target, True))
    runs = equal = changed = refused = 0
    differing = []
    for name, ir, required in programs:
        stem = os.path.join(work, name)
        reference = observed(ir, stem)
        if reference is None:
            if required:
                raise Unavailable('the backend does not compile generated program %s' % name)
            refused += 1
            continue
        if name == 'escape_reentry' and reference != (b'10\n', 0):
            differing.append('escape_reentry: expected 10 and exit 0')
        printed = call([opt, 'print', ir])
        for tier in ('default', 'release'):
            runs += 1
            optimized = call([opt, 'run', '--no-verify', tier, ir])
            if optimized.returncode != 0:
                differing.append('%s %s: the tier fails: %s' % (tier, name, optimized.stderr.decode('utf-8', 'replace')[:200].strip()))
                continue
            if optimized.stdout != printed.stdout:
                changed += 1
            if name == 'escape_reentry' and tier == 'release':
                callback = re.search(rb'define internal i64 @callback\([^{}]*\{(.*?)\n\}', optimized.stdout, re.S)
                if not callback or b'alloca ' not in callback.group(1):
                    differing.append('release escape_reentry: callback allocation was not promoted')
            with open(stem + '.' + tier + '.ir', 'wb') as f:
                f.write(optimized.stdout)
            got = observed(stem + '.' + tier + '.ir', stem + '.' + tier)
            if got is None:
                differing.append('%s %s: the backend compiles the program as written and not the optimized one' % (tier, name))
            elif got != reference:
                differing.append('%s %s: exits %s, as written %s%s' % (tier, name, got[1], reference[1], '' if got[0] == reference[0] else ', and prints other bytes'))
            else:
                equal += 1
    for line in differing[:12]:
        print('  differs: ' + line)
    print('  %d optimized runs, %d equal to the program as written; the tier changed the IR of %d; %d fixtures the x86_64 backend does not compile' % (runs, equal, changed, refused))
    if runs < 2 * len(SEEDS) or changed == 0:
        raise Unavailable('too few programs ran, or no tier changed any of them')
    sys.exit(1 if differing else 0)
except Unavailable as exc:
    print('optimized runs unavailable: %s' % exc, file=sys.stderr)
    sys.exit(2)
PY
}
runs_optimized=0
if [ "$HOST_ID" = linux-x86_64 ] && command -v cc >/dev/null 2>&1; then
  if ./bin/iyi build -o "$(native_path "$CGDRV")" src/compiler/tools/native_cg.iyi >"$WORK/cg.build.log" 2>&1; then
    runs_optimized=1
    optimized_runs_check "$DRV" || fail 'an optimized program does not run equal to the program as written'
  else
    cat "$WORK/cg.build.log" >&2
    fail 'native_cg did not build'
  fi
else
  host_limited 'optimized programs are run on Linux x86_64 with cc; on this host the optimizer is checked by its IR alone'
fi

echo '== 5. diamond-chain scaling'
# One local belongs to one diamond: its stores and load do not span other
# diamonds. A verified smaller copy checks the generator outside the timing.
# Each size is run five times, K and 2K interleaved, and the least figure is
# kept: the child's CPU time where the host reports it, so other jobs on the
# machine do not stretch it, and elapsed time elsewhere. The sizes below are
# where each shape starts.
if ! "$PY" - "$(native_path "$DRV")" "$(native_path "$WORK")" "${NATIVE_OPT_SCALE_K:-2048}" "${NATIVE_OPT_RELEASE_SCALE_K:-4096}" "${NATIVE_OPT_LOOP_SCALE_K:-2048}" "${NATIVE_OPT_ALLOC_SCALE_K:-4096}" "${NATIVE_OPT_INDEGREE_SCALE_K:-2048}" "${NATIVE_OPT_CALLBACK_SCALE_K:-2048}" <<'PY'
import os, subprocess, sys, time
try:
    import resource
except ImportError:
    resource = None
binary, work, text_k, text_release_k, text_loop_k, text_alloc_k, text_indegree_k, text_callback_k = sys.argv[1:]
try:
    k = int(text_k)
except ValueError:
    sys.exit('NATIVE_OPT_SCALE_K must be an integer')
if k < 64:
    sys.exit('NATIVE_OPT_SCALE_K must be at least 64')
try:
    release_k = int(text_release_k)
except ValueError:
    sys.exit('NATIVE_OPT_RELEASE_SCALE_K must be an integer')
if release_k < 64:
    sys.exit('NATIVE_OPT_RELEASE_SCALE_K must be at least 64')
try:
    loop_k = int(text_loop_k)
except ValueError:
    sys.exit('NATIVE_OPT_LOOP_SCALE_K must be an integer')
if loop_k < 64:
    sys.exit('NATIVE_OPT_LOOP_SCALE_K must be at least 64')
try:
    alloc_k = int(text_alloc_k)
except ValueError:
    sys.exit('NATIVE_OPT_ALLOC_SCALE_K must be an integer')
if alloc_k < 64:
    sys.exit('NATIVE_OPT_ALLOC_SCALE_K must be at least 64')
try:
    indegree_k = int(text_indegree_k)
except ValueError:
    sys.exit('NATIVE_OPT_INDEGREE_SCALE_K must be an integer')
if indegree_k < 64:
    sys.exit('NATIVE_OPT_INDEGREE_SCALE_K must be at least 64')
try:
    callback_k = int(text_callback_k)
except ValueError:
    sys.exit('NATIVE_OPT_CALLBACK_SCALE_K must be an integer')
if callback_k < 64:
    sys.exit('NATIVE_OPT_CALLBACK_SCALE_K must be at least 64')

def generate(n, path):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "scale"\n')
        f.write('target triple = "aarch64-apple-darwin"\n')
        f.write('target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
        f.write('define internal i64 @scale(i1 %c, i64 %start) {\nentry:\n')
        for i in range(n):
            f.write('  %%slot%d = alloca i64, align 8\n' % i)
        f.write('  br label %head0\n')
        for i in range(n):
            f.write('head%d:\n  br i1 %%c, label %%left%d, label %%right%d\n' % (i, i, i))
            f.write('left%d:\n  store i64 %d, ptr %%slot%d, align 8\n  br label %%join%d\n' % (i, i, i, i))
            f.write('right%d:\n  store i64 %d, ptr %%slot%d, align 8\n  br label %%join%d\n' % (i, i + 1, i, i))
            f.write('join%d:\n  %%value%d = load i64, ptr %%slot%d, align 8\n' % (i, i, i))
            previous = '%start' if i == 0 else '%%sum%d' % (i - 1)
            f.write('  %%sum%d = add i64 %s, %%value%d\n' % (i, previous, i))
            if i + 1 < n:
                f.write('  br label %%head%d\n' % (i + 1))
            else:
                f.write('  ret i64 %%sum%d\n' % i)
        f.write('}\n')

def generate_release(n, path):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "call-chain"\n')
        f.write('target triple = "aarch64-apple-darwin"\n')
        f.write('target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
        for i in range(n):
            linkage = 'external' if i == 0 else 'internal'
            f.write('define %s i64 @f%d(i64 %%x) {\nentry:\n' % (linkage, i))
            if i + 1 < n:
                f.write('  %%v = call i64 (i64) @f%d(i64 %%x)\n' % (i + 1))
                f.write('  %next = add i64 %v, 1\n  ret i64 %next\n}\n')
            else:
                f.write('  ret i64 %x\n}\n')

def generate_loops(n, path, nested):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "loop-scale"\n')
        f.write('target triple = "aarch64-apple-darwin"\n')
        f.write('target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
        if nested:
            f.write('declare external void @consume(i64)\n')
        f.write('define external i64 @loops(i64 %limit, i64 %seed) {\nentry:\n  br label %head0\n')
        for i in range(n):
            prev = 'entry' if i == 0 else 'head%d' % (i - 1)
            f.write('head%d:\n' % i)
            f.write('  %%iv%d = phi i64 [ 0, label %%%s ], [ %%next%d, label %%latch%d ]\n' % (i, prev, i, i))
            if not nested:
                previous = '%seed' if i == 0 else '%%acc%d' % (i - 1)
                f.write('  %%acc%d = phi i64 [ %s, label %%%s ], [ %%sum%d, label %%latch%d ]\n' % (i, previous, prev, i, i))
            f.write('  %%cond%d = icmp slt i64 %%iv%d, %%limit\n' % (i, i))
            if nested:
                inside = 'head%d' % (i + 1) if i + 1 < n else 'body'
                outside = 'done' if i == 0 else 'latch%d' % (i - 1)
            else:
                inside = 'latch%d' % i
                outside = 'head%d' % (i + 1) if i + 1 < n else 'done'
            f.write('  br i1 %%cond%d, label %%%s, label %%%s\n' % (i, inside, outside))
        if nested:
            f.write('body:\n  call void (i64) @consume(i64 %%iv%d)\n  br label %%latch%d\n' % (n - 1, n - 1))
        for i in range(n):
            f.write('latch%d:\n' % i)
            if not nested:
                f.write('  %%sum%d = add i64 %%acc%d, %%iv%d\n' % (i, i, i))
            f.write('  %%next%d = add i64 %%iv%d, 1\n  br label %%head%d\n' % (i, i, i))
        result = '%seed' if nested else '%%acc%d' % (n - 1)
        f.write('done:\n  ret i64 %s\n}\n' % result)

def generate_allocations(n, path):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "allocation-scale"\n')
        f.write('target triple = "aarch64-apple-darwin"\n')
        f.write('target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
        f.write('declare external void @consume_allocation(ptr)\n')
        f.write('define internal ptr @__iyi_new(i64 %size, i64 %type, i64 %flags) {\nentry:\n  ret ptr null\n}\n')
        # Local sites sit in a helper that reaches no declaration; the escaping sites call the
        # declared sink, which the rule treats as a possible callback into the external root.
        f.write('define internal void @local_sites() {\nentry:\n')
        for i in range(0, n, 2):
            f.write('  %%p%d = call ptr (i64, i64, i64) @__iyi_new(i64 8, i64 1, i64 2)\n' % i)
            f.write('  store i64 %d, ptr %%p%d, align 8\n' % (i, i))
        f.write('  ret void\n}\n')
        f.write('define internal void @escaping_sites() {\nentry:\n')
        for i in range(1, n, 2):
            f.write('  %%p%d = call ptr (i64, i64, i64) @__iyi_new(i64 8, i64 1, i64 2)\n' % i)
            f.write('  call void (ptr) @consume_allocation(ptr %%p%d)\n' % i)
        f.write('  ret void\n}\n')
        f.write('define external void @allocations() {\nentry:\n  call void () @local_sites()\n  call void () @escaping_sites()\n  ret void\n}\n')

def generate_indegree(n, path):
    # Both N indirect callers and N declarations can reach N address-taken
    # callbacks. The recursion hub must represent that relation in O(N) edges.
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "high-indegree"\n')
        f.write('target triple = "aarch64-apple-darwin"\n')
        f.write('target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
        f.write('declare external void @register(ptr)\n')
        for i in range(n):
            f.write('declare external void @decl%d()\n' % i)
        for i in range(n):
            f.write('define internal void @cb%d() [noinline] {\nentry:\n  ret void\n}\n' % i)
            f.write('define internal void @caller%d(ptr %%next) [noinline] {\nentry:\n' % i)
            f.write('  call void () %%next()\n  call void () @decl%d()\n  ret void\n}\n' % i)
        f.write('define external void @drive() {\nentry:\n')
        for i in range(n):
            f.write('  call void (ptr) @register(ptr @cb%d)\n' % i)
            f.write('  call void (ptr) @caller%d(ptr @cb%d)\n' % (i, i))
        f.write('  ret void\n}\n')

def generate_callbacks(n, path):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('; iyi-ir 1\nsource_filename = "callback-scale"\n')
        f.write('target triple = "aarch64-apple-darwin"\n')
        f.write('target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"\n')
        f.write('declare external void @register(ptr)\n')
        f.write('define internal ptr @__iyi_new(i64 %size, i64 %type, i64 %flags) {\nentry:\n  ret ptr null\n}\n')
        f.write('define internal void @consume(i64 %v) {\nentry:\n  ret void\n}\n')
        for i in range(n):
            f.write('define internal i64 @cb%d(ptr %%next, i64 %%d) [noinline] {\nentry:\n' % i)
            f.write('  %p = call ptr (i64, i64, i64) @__iyi_new(i64 160, i64 1, i64 2)\n')
            f.write('  %r = call i64 (ptr, i64) %next(ptr %next, i64 %d)\n')
            f.write('  %v = load i64, ptr %p, align 8\n  %sum = add i64 %v, %r\n  ret i64 %sum\n}\n')
            f.write('define internal i64 @leaf%d(i64 %%d) [noinline] {\nentry:\n' % i)
            f.write('  %p = call ptr (i64, i64, i64) @__iyi_new(i64 8, i64 1, i64 2)\n')
            f.write('  %v = load i64, ptr %p, align 8\n  call void (i64) @consume(i64 %v)\n  ret i64 %v\n}\n')
        f.write('define external i64 @drive(i64 %d) {\nentry:\n')
        for i in range(n):
            f.write('  call void (ptr) @register(ptr @cb%d)\n' % i)
            f.write('  %%v%d = call i64 (i64) @leaf%d(i64 %%d)\n' % (i, i))
            f.write('  %%sum%d = add i64 %s, %%v%d\n' % (i, '%d' if i == 0 else '%%sum%d' % (i - 1), i))
        f.write('  ret i64 %%sum%d\n}\n' % (n - 1))

def child_cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime

def prepare(n, tier='default', shape='calls'):
    if tier == 'release':
        path = os.path.join(work, '%s-%d.ir' % (shape, n))
        if shape == 'calls':
            generate_release(n, path)
        elif shape == 'allocations':
            generate_allocations(n, path)
        elif shape == 'high-indegree':
            generate_indegree(n, path)
        elif shape == 'callbacks':
            generate_callbacks(n, path)
        else:
            generate_loops(n, path, shape == 'nested-loops')
    else:
        path = os.path.join(work, 'scale-%d.ir' % n)
        generate(n, path)
    return path

def run(n, verified, repeats=1, tier='default', shape='calls', path=None):
    if path is None:
        path = prepare(n, tier, shape)
    cmd = [binary, 'run', '--verify-each' if verified else '--no-verify', tier, path]
    least = None
    for _ in range(repeats):
        before = child_cpu() if resource else 0.0
        start = time.monotonic()
        try:
            output = subprocess.PIPE if verified and shape != 'calls' and tier == 'release' else subprocess.DEVNULL
            completed = subprocess.run(cmd, stdout=output, stderr=subprocess.PIPE, timeout=180)
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise RuntimeError('scale run could not complete: %s' % exc)
        elapsed = time.monotonic() - start
        if completed.returncode != 0:
            raise RuntimeError('scale run failed (%d): %s' %
                               (completed.returncode, completed.stderr.decode('utf-8', 'replace')))
        if verified and tier == 'release' and shape in ('sequential-loops', 'nested-loops'):
            if completed.stdout.count(b' = phi ') < n:
                raise RuntimeError('%s scale input lost loop headers' % shape)
        if verified and tier == 'release' and shape == 'allocations':
            kept = sum(1 for line in completed.stdout.splitlines()
                       if b'call ' in line and b'@__iyi_new(' in line)
            if kept < n // 2 or kept >= n:
                raise RuntimeError('allocation scale must retain escaping sites and promote local sites: %d/%d kept' % (kept, n))
        if verified and tier == 'release' and shape == 'high-indegree':
            if b'@caller0(' not in completed.stdout or b'@cb0(' not in completed.stdout:
                raise RuntimeError('high-indegree scale lost caller or callback functions')
        if verified and tier == 'release' and shape == 'callbacks':
            kept = sum(1 for line in completed.stdout.splitlines()
                       if b'call ' in line and b'@__iyi_new(' in line)
            if kept != n:
                raise RuntimeError('callback scale must keep callbacks and promote leaves: %d/%d kept' % (kept, n))
        spent = child_cpu() - before if resource else elapsed
        if least is None or spent < least:
            least = spent
    return least

ROUNDS = 5

def scaling(k, tier='default', shape='calls'):
    # K and 2K alternate, the order flipping each round, and each keeps its
    # least figure. Timed in two blocks, a slow spell on a shared runner fell
    # on one size alone: a Linux diamond 2K block once read 1.079 s against a
    # 0.355 s K block, a 3.035 ratio from a pass 30 Linux runs put at 1.97-2.63.
    small_path = prepare(k, tier, shape)
    large_path = prepare(2 * k, tier, shape)
    small = large = None
    i = 0
    # Elapsed time takes the neighbours' too (no `resource` on Windows): over the bound, it is told from twice the rounds. A
    # Windows runner once read 1.563 s against 0.515 s, a 3.035 ratio from loops four runs put at 2.04-2.18.
    while i < ROUNDS or (not resource and i < 2 * ROUNDS and large > 3.0 * small):
        order = ((k, small_path), (2 * k, large_path))
        for n, path in (order if i % 2 == 0 else order[::-1]):
            spent = run(n, False, 1, tier, shape, path)
            if n == k:
                small = spent if small is None else min(small, spent)
            else:
                large = spent if large is None else min(large, spent)
        i += 1
    return small, large

def method():
    return '%s, least of %d, interleaved' % ('cpu' if resource else 'elapsed', ROUNDS)

failed = False

def judge(k, name, tier='default', shape='calls'):
    # A ratio means something from half a second on. How many that takes is the machine's: the sizes double until the larger run
    # is long enough (a Windows machine read 0.922 s and, idle, 0.359 s for the same 4096 diamonds).
    global failed
    try:
        run(max(8, k // 8), True, tier=tier, shape=shape)
        small, large = scaling(k, tier, shape)
        doublings = 0
        while large < 0.5 and doublings < 4:
            k *= 2
            doublings += 1
            small, large = scaling(k, tier, shape)
        ratio = large / small if small > 0 else float('inf')
        print('  %s K=%d %.3fs, 2K=%d %.3fs, ratio %.3f (%s)' % (name, k, small, 2 * k, large, ratio, method()))
        if large < 0.5:
            raise RuntimeError('%s: the 2K run is under 0.5s' % name)
        if ratio > 3.0:
            raise RuntimeError('%s: 2K/K exceeds 3.0' % name)
    except RuntimeError as exc:
        print(str(exc), file=sys.stderr)
        failed = True

judge(k, 'diamonds')
print('== 6. release call-chain scaling')
judge(release_k, 'calls', 'release')
for shape in ('sequential-loops', 'nested-loops', 'allocations', 'callbacks'):
    print('== 6. release %s scaling' % shape)
    judge({'allocations': alloc_k, 'callbacks': callback_k}.get(shape, loop_k), shape, 'release', shape)
print('== 6. release high-indegree scaling')
try:
    run(8, True, tier='release', shape='high-indegree')
    small_path = os.path.join(work, 'call-edges-small.ir')
    large_path = os.path.join(work, 'call-edges-large.ir')
    generate_indegree(indegree_k, small_path)
    generate_indegree(2 * indegree_k, large_path)
    mutation_k = max(64, indegree_k // 16)
    generate_indegree(mutation_k, os.path.join(work, 'call-edges-mut-small.ir'))
    generate_indegree(2 * mutation_k, os.path.join(work, 'call-edges-mut-large.ir'))

    def edge_count(path):
        try:
            result = subprocess.run([binary, 'call-edges', path], stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, timeout=180)
            if result.returncode != 0:
                raise RuntimeError(result.stderr.decode('utf-8', 'replace'))
            count = int(result.stdout.strip())
            if count <= 0:
                raise ValueError('edge count must be positive')
            return count
        except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
            raise RuntimeError('call-graph edge count failed: %s' % exc)

    for measurement in range(1, 4):
        small = edge_count(small_path)
        large = edge_count(large_path)
        ratio = large / small
        print('  high-indegree run %d: K=%d %d edges, 2K=%d %d edges, ratio %.6f' %
              (measurement, indegree_k, small, 2 * indegree_k, large, ratio))
        if ratio > 3.0:
            raise RuntimeError('high-indegree 2K/K exceeds 3.0')
        if small != 6 * indegree_k + 2 or large != 12 * indegree_k + 2:
            raise RuntimeError('high-indegree graph has an unexpected edge count')
except RuntimeError as exc:
    print(str(exc), file=sys.stderr)
    failed = True
sys.exit(1 if failed else 0)
PY
then
  fail 'optimizer scale contract failed'
fi


echo '== 7. mutation proofs, each rebuilding iyi-opt'
prove_mutation 'ENTRY: preserve entry-frame identities' src/compiler/ir/opt/inline.iyi \
  '  return false if top_level?(fn) || fn.name == "__iyi_program" || fn.name == "__iyi_enter" # mutation entry-frame: preserve entry identities' \
  '  return false if false # mutation entry-frame: preserve entry identities' \
  -- entry_mutation_check || fail 'ENTRY was not caught'
mutation_result ENTRY
prove_mutation 'M1: iterated phi frontier' src/compiler/ir/opt/mem2reg.iyi \
  '          work << y # iterate: phi blocks define the slot too' \
  '          work << y if false # iterate: phi blocks define the slot too' \
  -- mutation_check M1 mem2reg nested_loops || fail 'M1 was not caught'
mutation_result M1
prove_mutation 'M2: stores have side effects' src/compiler/ir/opt/effects.iyi \
  '  return true if i.op == Op::Store # mutation M2: stores have side effects' \
  '  return false if i.op == Op::Store # mutation M2: stores have side effects' \
  -- mutation_check M2 dce keep_store || fail 'M2 was not caught'
mutation_result M2
prove_mutation 'ILD: a loop holds only the blocks that end in its back-edge' src/compiler/ir/opt/inline.iyi \
  '      cfg.preds(block).each { |from| work << from if cfg.reachable?(from) } # mutation ILD: every block that reaches the back-edge is in the loop' \
  '      nil # mutation ILD: every block that reaches the back-edge is in the loop' \
  -- mutation_check ILD inline loop_site_deep || fail 'ILD was not caught'
mutation_result ILD
prove_mutation 'SP1: a change leaves the passes before it settled' src/compiler/ir/opt/pipeline.iyi \
  '  fn.settled = fn.settled & undisturbed(id) if changed # mutation SP1: a change unsettles the passes it brings work' \
  '  nil # mutation SP1: a change unsettles the passes it brings work' \
  -- mutation_check SP1 release full release || fail 'SP1 was not caught'
mutation_result SP1
prove_mutation 'KT1: two keys with the same first slot are one key' src/compiler/ir/opt/cse.iyi \
  '      return slot if @hashes[id] == hash && same_words?(id, from) # mutation KT1: a slot is taken by its key alone' \
  '      return slot # mutation KT1: a slot is taken by its key alone' \
  -- mutation_check KT1 release nested_objects release || fail 'KT1 was not caught'
mutation_result KT1
prove_mutation 'M3: replace phi uses' src/compiler/ir/opt/edit.iyi \
  '      set_operand(use.user, use.index, value) # mutation M3: phi uses too' \
  '      set_operand(use.user, use.index, value) unless use.user.op == Op::Phi # mutation M3: phi uses too' \
  -- mutation_check M3 mem2reg loop || fail 'M3 was not caught'
mutation_result M3
prove_mutation 'M4: intersect advances first finger' src/compiler/ir/opt/analysis.iyi \
  '        a = @rows[a] - 1 # mutation M4: advance the first finger' \
  '        a = @rows[b] - 1 # mutation M4: advance the first finger' \
  -- mutation_check M4 mem2reg diamond || fail 'M4 was not caught'
mutation_result M4
prove_mutation 'M5: signed integer comparison' src/compiler/ir/opt/fold.iyi \
  '    return lhs_value < rhs_value # mutation M5: signed comparison' \
  '    return lhs_value.unsafe_to_u64 < rhs_value.unsafe_to_u64 # mutation M5: signed comparison' \
  -- mutation_check M5 simplify fold_icmp_signed || fail 'M5 was not caught'
mutation_result M5
prove_mutation 'ESCULE: an unsigned less-or-equal of equal operands folds as less-than' src/compiler/ir/opt/fold.iyi \
  'au <= cu' \
  'au < cu' \
  -- mutation_check ESCULE simplify review_fold_unsigned_equal || fail 'ESCULE was not caught'
mutation_result ESCULE
prove_mutation 'ESCXOR: an exclusive or folds as an inclusive or' src/compiler/ir/opt/fold.iyi \
  'when Op::Xor then a ^ c' \
  'when Op::Xor then a | c' \
  -- mutation_check ESCXOR simplify review_fold_xor_overlap || fail 'ESCXOR was not caught'
mutation_result ESCXOR
prove_mutation 'M6: argument mapping' src/compiler/ir/opt/inline.iyi \
  '    values[callee.params[k]] = call.args[k + 1] # mutation S6-arg: actual argument to parameter' \
  '    values[callee.params[k]] = call.args[callee.params.size - k] # mutation S6-arg: actual argument to parameter' \
  -- mutation_check M6 inline leaf_two || fail 'M6 was not caught'
mutation_result M6
prove_mutation 'M7: every return reaches the phi' src/compiler/ir/opt/inline.iyi \
  '      result.add_incoming(mapped_value(term.args[0], values), dest) # mutation S6-return: every return edge' \
  '      result.add_incoming(mapped_value(term.args[0], values), dest) if result.args.empty? # mutation S6-return: every return edge' \
  -- mutation_check M7 inline returns || fail 'M7 was not caught'
mutation_result M7
prove_mutation 'M8: actual field offset' src/compiler/ir/opt/sroa.iyi \
  '      offset = offset + mod.layout.offset_of(type, index) # mutation S6-offset: select the actual field' \
  '      offset = offset + mod.layout.offset_of(type, 0) # mutation S6-offset: select the actual field' \
  -- mutation_check M8 sroa fields || fail 'M8 was not caught'
mutation_result M8
prove_mutation 'SP1: a slot of any number of scalars is split' src/compiler/ir/opt/sroa.iyi \
  '    if slot.fields.size >= most_split # split-leaves' \
  '    if false # split-leaves' \
  -- mutation_check SP1 sroa split_nested_keep || fail 'SP1 was not caught'
mutation_result SP1
prove_mutation 'SP2: an array of any length is walked' src/compiler/ir/opt/sroa.iyi \
  '    if type.count > most_split.to_i64 # split-count' \
  '    if false # split-count' \
  -- mutation_check SP2 sroa split_empty_keep || fail 'SP2 was not caught'
mutation_result SP2
prove_mutation 'SZ1: a length past the slot' src/compiler/ir/opt/sroa.iyi \
  'address.base.nil? && address.offset == expected # mutation SZ-len' \
  'address.base.nil? && address.offset >= expected # mutation SZ-len' \
  -- mutation_check SZ1 sroa memset_sizeof_double || fail 'SZ1 was not caught'
mutation_result SZ1
prove_mutation 'FO1: an unsigned subtract of equal constants borrows' src/compiler/ir/opt/fold.iyi \
  '      return {value, ua < ub}' \
  '      return {value, ua <= ub}' \
  -- mutation_check FO1 simplify fold_overflow_const || fail 'FO1 was not caught'
mutation_result FO1
prove_mutation 'BG1: the cleanup after the stack barrier pass waits for an escape rewrite' src/compiler/ir/opt/pipeline.iyi \
  'selective_escape && !gate_changed && !barrier_changed # barrier-gate' \
  'selective_escape && !gate_changed # barrier-gate' \
  -- mutation_check BG1 release barrier_sroa || fail 'BG1 was not caught'
mutation_result BG1
prove_mutation 'GZ1: any constant index is zero' src/compiler/ir/opt/simplify.iyi \
  '      return false unless int_value(gep.args[k]) == 0_i64' \
  '      return false if int_value(gep.args[k]).nil?' \
  -- mutation_check GZ1 simplify gep_nonzero_keep || fail 'GZ1 was not caught'
mutation_result GZ1
prove_mutation 'PB1: a sum of a base and an index loses its constant to a second one' src/compiler/ir/opt/simplify.iyi \
  ' || (from.is_a?(Inst) && from.as(Inst).op == Op::Add) # place-sum-stays' \
  ' # place-sum-stays' \
  -- mutation_check PB1 simplify place_behind_keep || fail 'PB1 was not caught'
mutation_result PB1
prove_mutation 'PB2: a pointer is moved on the wrong way' src/compiler/ir/opt/simplify.iyi \
  '@builder.const_int(sum.type, offset.as(Int64))]' \
  '@builder.const_int(sum.type, 0_i64 - offset.as(Int64))]' \
  -- mutation_check PB2 simplify place_behind || fail 'PB2 was not caught'
mutation_result PB2
prove_mutation 'NR1: the range check one past the upper edge is taken for the narrowing check' src/compiler/ir/opt/simplify.iyi \
  'c2.as(Int64) == (1_i64 << (narrow - 1)) - 1_i64 # narrow-range' \
  'c2.as(Int64) == (1_i64 << (narrow - 1)) # narrow-range' \
  -- mutation_check NR1 simplify narrow_range_other || fail 'NR1 was not caught'
mutation_result NR1
prove_mutation 'NR2: the predicates of the two compares are not looked at' src/compiler/ir/opt/simplify.iyi \
  'return nil unless low.aux_int == IntPredicate::SLT.value.to_i64 && high.aux_int == IntPredicate::SGT.value.to_i64' \
  'return nil unless low.aux_int >= 0_i64' \
  -- mutation_check NR2 simplify narrow_range_other || fail 'NR2 was not caught'
mutation_result NR2
prove_mutation 'OC1: either of two compares is asked for as both' src/compiler/ir/opt/simplify.iyi \
  '    run = outside(run, bits) if either # one-compare-either' \
  '    run = outside(run, bits) if false # one-compare-either' \
  -- mutation_check OC1 simplify one_compare || fail 'OC1 was not caught'
mutation_result OC1
prove_mutation 'OC2: two pieces of the numbers are taken for the first of them' src/compiler/ir/opt/between.iyi \
  '    return nil if b.more > last &- step # between-two-pieces' \
  '    return nil if false # between-two-pieces' \
  -- mutation_check OC2 simplify one_compare_keep || fail 'OC2 was not caught'
mutation_result OC2
prove_mutation 'OC3: the two compares are of any two values' src/compiler/ir/opt/simplify.iyi \
  'same_value?(x, b.args[0]) && !indeterminate?(x) && !pointer_derived?(x) # one-compare-same' \
  '!indeterminate?(x) && !pointer_derived?(x) # one-compare-same' \
  -- mutation_check OC3 simplify one_compare_keep || fail 'OC3 was not caught'
mutation_result OC3
prove_mutation 'OC4: a subtraction comes on top of a compare that is read again' src/compiler/ir/opt/simplify.iyi \
  '      return nil unless @du.use_count(a) == 1 && @du.use_count(b) == 1 # one-compare-for-two' \
  '      return nil unless @du.use_count(b) >= 1 # one-compare-for-two' \
  -- mutation_check OC4 simplify one_compare_keep || fail 'OC4 was not caught'
mutation_result OC4
prove_mutation 'SZ1: a size is taken for an address' src/compiler/ir/opt/simplify.iyi \
  '  !(at.is_a?(Inst) && at.as(Inst).op == Op::ConstNull) # size-of-is-no-address' \
  '  true # size-of-is-no-address' \
  -- mutation_check SZ1 simplify size_of || fail 'SZ1 was not caught'
mutation_result SZ1
prove_mutation 'SZ2: the address of a global is taken for a size' src/compiler/ir/opt/simplify.iyi \
  '  !(at.is_a?(Inst) && at.as(Inst).op == Op::ConstNull) # size-of-is-no-address' \
  '  false # size-of-is-no-address' \
  -- mutation_check SZ2 simplify size_of_keep || fail 'SZ2 was not caught'
mutation_result SZ2
prove_mutation 'SS1: a joined way hands on what the other one does' src/compiler/ir/opt/ifconv.iyi \
  '      at = phi.targets[0] == yes ? 0 : 1 # joined-ways' \
  '      at = phi.targets[0] == yes ? 1 : 0 # joined-ways' \
  -- mutation_check SS1 ifconv same_store || fail 'SS1 was not caught'
mutation_result SS1
prove_mutation 'SS2: stores to two places are joined' src/compiler/ir/opt/ifconv.iyi \
  '    next unless twin_of(other.args[1], twins) == last.args[1] && last.args[0].type == other.args[0].type # joined-place' \
  '    next unless last.args[0].type == other.args[0].type # joined-place' \
  -- mutation_check SS2 ifconv same_store_keep || fail 'SS2 was not caught'
mutation_result SS2
prove_mutation 'SS3: volatile stores are joined' src/compiler/ir/opt/ifconv.iyi \
  '  return false if aux.volatile || aux.ordering != Ordering::NotAtomic || aux.align < 0 # joined-plain' \
  '  return false if aux.align < 0 # joined-plain' \
  -- mutation_check SS3 ifconv same_store_keep || fail 'SS3 was not caught'
mutation_result SS3
prove_mutation 'SS4: a sum made on both ways is still known not to wrap' src/compiler/ir/opt/ifconv.iyi \
  '      plain = new_inst(inst.op, inst.type, inst.args.map { |arg| twin_of(arg, twins) }) # joined-no-flags' \
  '      plain = new_inst(inst.op, inst.type, inst.args.map { |arg| twin_of(arg, twins) }, inst.aux_int) # joined-no-flags' \
  -- mutation_check SS4 ifconv same_store || fail 'SS4 was not caught'
mutation_result SS4
prove_mutation 'SS5: a branch that is hardly taken is a choice' src/compiler/ir/opt/ifconv.iyi \
  '    next if cond.is_a?(Inst) && cond.as(Inst).op == Op::Intrinsic # joined-unhinted' \
  '    next if false # joined-unhinted' \
  -- mutation_check SS5 ifconv same_store_keep || fail 'SS5 was not caught'
mutation_result SS5
prove_mutation 'SS6: a difference that is read again is left out' src/compiler/ir/opt/ifconv.iyi \
  '  return -1 unless reads == 2 ' \
  '  return -1 unless reads >= 2 ' \
  -- mutation_check SS6 ifconv same_store || fail 'SS6 was not caught'
mutation_result SS6
prove_mutation 'SS7: what two of the second way are alike to is made twice' src/compiler/ir/opt/ifconv.iyi \
  '      shared << twin unless shared.includes?(twin) # joined-twin-once' \
  '      shared << twin # joined-twin-once' \
  -- mutation_check SS7 ifconv same_store || fail 'SS7 was not caught'
mutation_result SS7
prove_mutation 'FM1: the loop behind a wide fill begins at the start again' src/compiler/ir/opt/fills.iyi \
  'builder.gep(mod.types.int8, base, [last] of Value), rest) # fill-goes-on' \
  'base, rest) # fill-goes-on' \
  -- mutation_check FM1 idiom fill_moving || fail 'FM1 was not caught'
mutation_result FM1
prove_mutation 'FM2: a fill that began before is filled from its start' src/compiler/ir/opt/fills.iyi \
  '    next unless int_value(comes_from(filled, body, true)) == 0_i64 # fill-from-nothing' \
  '    next if int_value(comes_from(filled, body, true)).nil? # fill-from-nothing' \
  -- mutation_check FM2 idiom fill_moving_keep || fail 'FM2 was not caught'
mutation_result FM2
prove_mutation 'FM3: volatile stores are made sixteen bytes wide' src/compiler/ir/opt/fills.iyi \
  '    next if aux.volatile || aux.ordering != Ordering::NotAtomic # fill-plain' \
  '    next if false # fill-plain' \
  -- mutation_check FM3 idiom fill_moving_keep || fail 'FM3 was not caught'
mutation_result FM3
prove_mutation 'FM4: a wide fill stops at the count rounded down, which leaves out none of a whole number of turns' src/compiler/ir/opt/fills.iyi \
  'builder.sub(fill.count, builder.const_int(i64, 1_i64)), builder.const_int(i64, 0_i64 - FILL_STEP)) # fill-whole-turns' \
  'fill.count, builder.const_int(i64, 0_i64 - FILL_STEP)) # fill-whole-turns' \
  -- mutation_check FM4 idiom fill_moving || fail 'FM4 was not caught'
mutation_result FM4
prove_mutation 'FM5: the pointer goes on by anything' src/compiler/ir/opt/fills.iyi \
  'int_value(moved.args[1]).as(Int64) * unit.bits.to_i64 == size * 8_i64' \
  'int_value(moved.args[1]).as(Int64) * unit.bits.to_i64 > 0_i64' \
  -- mutation_check FM5 idiom fill_moving_keep || fail 'FM5 was not caught'
mutation_result FM5
prove_mutation 'CR1: a load between the stores does not break their run' src/compiler/ir/opt/idiom.iyi \
  '      elsif inst.op != Op::Gep # constant-run-broken: anything else may read what is not yet written' \
  '      elsif inst.op != Op::Gep && inst.op != Op::Load # constant-run-broken' \
  -- mutation_check CR1 idiom constant_run_keep || fail 'CR1 was not caught'
mutation_result CR1
prove_mutation 'CR2: stores with an element between them are one run' src/compiler/ir/opt/idiom.iyi \
  '        unless !run.empty? && from == base && at == next_at # constant-run-adjacent' \
  '        unless !run.empty? && from == base # constant-run-adjacent' \
  -- mutation_check CR2 idiom constant_run_keep || fail 'CR2 was not caught'
mutation_result CR2
prove_mutation 'CR3: a volatile store is copied from a constant' src/compiler/ir/opt/idiom.iyi \
  '  return 0_i64 if aux.volatile || aux.ordering != Ordering::NotAtomic # constant-run-plain' \
  '  return 0_i64 if aux.ordering != Ordering::NotAtomic # constant-run-plain' \
  -- mutation_check CR3 idiom constant_run_keep || fail 'CR3 was not caught'
mutation_result CR3
prove_mutation 'CR4: the uses held before a run was copied are read after it' src/compiler/ir/opt/idiom.iyi \
  '  KeptTables.forget(fn) if changed # constant-run-forget: the passes behind ask who uses what' \
  '  # constant-run-forget' \
  -- unsaid_mutation_check CR4 idiom constant_run_uses || fail 'CR4 was not caught'
mutation_result CR4
prove_mutation 'SB1: bytes stored at places that are not in a row are one word' src/compiler/ir/opt/bytes.iyi \
  '        break unless here.base == spot.base && here.index == spot.index && here.offset == spot.offset &+ found.size.to_i64 # stored-in-a-row' \
  '        break unless here.base == spot.base && here.index == spot.index # stored-in-a-row' \
  -- mutation_check SB1 idiom store_bytes_keep || fail 'SB1 was not caught'
mutation_result SB1
prove_mutation 'SB2: bytes stored out of their order are one word' src/compiler/ir/opt/bytes.iyi \
  '        break unless byte.from == word && byte.place == (big ? one.place - found.size : found.size)                        # stored-byte-next' \
  '        break unless byte.from == word # stored-byte-next' \
  -- mutation_check SB2 idiom store_bytes_keep || fail 'SB2 was not caught'
mutation_result SB2
prove_mutation 'SB3: a read between the stores does not break their run' src/compiler/ir/opt/bytes.iyi \
  '      elsif !pure?(inst) # stored-unread' \
  '      elsif false # stored-unread' \
  -- mutation_check SB3 idiom store_bytes_keep || fail 'SB3 was not caught'
mutation_result SB3
prove_mutation 'SB4: a volatile byte is stored with its neighbours' src/compiler/ir/opt/bytes.iyi \
  '    return nil unless inst.op == Op::Store && !opaque?(inst) && inst.args[0].type.int? && inst.args[0].type.bits == 8' \
  '    return nil unless inst.op == Op::Store && inst.args[0].type.int? && inst.args[0].type.bits == 8' \
  -- mutation_check SB4 idiom store_bytes_keep || fail 'SB4 was not caught'
mutation_result SB4
prove_mutation 'SB5: a widening two words share hides their byte' src/compiler/ir/opt/bytes.iyi \
  '    if v.is_a?(Inst) && deep < MOST_DEEP && (root || v.as(Inst).op == Op::ZExt || @uses.use_count(v) == 1)' \
  '    if v.is_a?(Inst) && deep < MOST_DEEP && (root || @uses.use_count(v) == 1)' \
  -- mutation_check SB5 idiom shared_bytes || fail 'SB5 was not caught'
mutation_result SB5
prove_mutation 'SF1: traps that hand another line to the same call are one' src/compiler/ir/opt/layout.iyi \
  '  return false unless a.op == b.op && a.type == b.type && a.aux_int == b.aux_int && a.arg_count == b.arg_count' \
  '  return false unless a.op == b.op && a.type == b.type && a.arg_count == b.arg_count' \
  -- mutation_check SF1 layout shared_failure_keep || fail 'SF1 was not caught'
mutation_result SF1
prove_mutation 'SF2: traps that hand another value to the same call are one' src/compiler/ir/opt/layout.iyi \
  '  return false unless a.is_a?(Inst) && b.is_a?(Inst)
  at = left' \
  '  return true unless a.is_a?(Inst) && b.is_a?(Inst)
  at = left' \
  -- mutation_check SF2 layout shared_failure_keep || fail 'SF2 was not caught'
mutation_result SF2
prove_mutation 'SF3: the branches to a second trap stay where they were' src/compiler/ir/opt/layout.iyi \
  '        targets[k] = other # share-failure-block' \
  '        # share-failure-block' \
  -- mutation_check SF3 layout shared_failure || fail 'SF3 was not caught'
mutation_result SF3
prove_mutation 'SF4: traps written at two lines are one, and a trace names the first for both' src/compiler/ir/opt/layout.iyi \
  '  return false if a.op == Op::Call && !same_place?(a.loc, b.loc) # share-failure-place' \
  '  # share-failure-place' \
  -- mutation_check SF4 layout shared_failure_keep || fail 'SF4 was not caught'
mutation_result SF4
prove_mutation 'LB9: an index that is not below zero is counted from the end' src/compiler/ir/opt/bounds.iyi \
  '      return value(inst.args[2]) if known # bounds-from-the-end' \
  '      return value(inst.args[1]) if known # bounds-from-the-end' \
  -- mutation_check LB9 bounds from_end || fail 'LB9 was not caught'
mutation_result LB9
prove_mutation 'UN2: a loop is written out a turn short' src/compiler/ir/opt/unroll.iyi \
  '      return turns unless inside?(' \
  '      return turns - 1 unless inside?(' \
  -- mutation_check UN2 unroll few || fail 'UN2 was not caught'
mutation_result UN2
prove_mutation 'UN3: every turn begins as the first' src/compiler/ir/opt/unroll.iyi \
  'turn == 0 ? incoming(phi, entry) : ' \
  'turn >= 0 ? incoming(phi, entry) : ' \
  -- mutation_check UN3 unroll few || fail 'UN3 was not caught'
mutation_result UN3
prove_mutation 'UN4: a loop is written out whatever it comes to' src/compiler/ir/opt/unroll.iyi \
  '      next if size_of(header, latch, entry, blocks) * (turns + 1) > SIZE_MOST # unroll-size' \
  '      # unroll-size' \
  -- mutation_check UN4 unroll few_keep || fail 'UN4 was not caught'
mutation_result UN4
prove_mutation 'UN5: a call is made in every copy' src/compiler/ir/opt/unroll.iyi \
  '      inst.op == Op::Call || inst.op == Op::Alloca' \
  '      inst.op == Op::Alloca' \
  -- mutation_check UN5 unroll few_keep || fail 'UN5 was not caught'
mutation_result UN5
prove_mutation 'UN6: a loop with two ways back is none' src/compiler/ir/opt/unroll.iyi \
  '      return false if goes_round?(b) || !copyable?(@cfg.block(b)) # unroll-inner' \
  '      return false if latch_of(b) >= 0 || !copyable?(@cfg.block(b)) # unroll-inner' \
  -- mutation_check UN6 unroll few_keep || fail 'UN6 was not caught'
mutation_result UN6
prove_mutation 'UN7: a sum that begins with a number is one' src/compiler/ir/opt/unroll.iyi \
  '      going_on = counters.select { |phi| known.has_key?(incoming(phi, latch)) || !int_value(incoming(phi, latch)).nil? } # unroll-counters' \
  '      going_on = counters # unroll-counters' \
  -- mutation_check UN7 unroll few_keep || fail 'UN7 was not caught'
mutation_result UN7
prove_mutation 'RE1: a call leaves what was read' src/compiler/ir/opt/reload.iyi \
  '    writes_memory?(inst) || opaque?(inst) ? 2 : 0 # reload-calls' \
  '    0 # reload-calls' \
  -- mutation_check RE1 reload walk_keep || fail 'RE1 was not caught'
mutation_result RE1
prove_mutation 'RE2: no two places of an object share a byte' src/compiler/ir/opt/reload.iyi \
  '(0_i64 &- ahead).unsafe_to_u64 >= other.size.unsafe_to_u64 # reload-apart' \
  'true # reload-apart' \
  -- mutation_check RE2 reload walk_keep || fail 'RE2 was not caught'
mutation_result RE2
prove_mutation 'RE3: a field is read before anything looks at the object' src/compiler/ir/opt/reload.iyi \
  'if meets?(looked[b], @beside[k]) && readable_before?(b, @places[k]) # reload-looked-at' \
  'if readable_before?(b, @places[k]) # reload-looked-at' \
  -- mutation_check RE3 reload walk_keep || fail 'RE3 was not caught'
mutation_result RE3
prove_mutation 'RE4: a read made anew has the alignment of its type' src/compiler/ir/opt/reload.iyi \
  'MemAux.plain(place.align))' \
  'MemAux.plain)' \
  -- mutation_check RE4 reload walk || fail 'RE4 was not caught'
mutation_result RE4
prove_mutation 'RE5: a look at the next object is one at this' src/compiler/ir/opt/reload.iyi \
  '            set(hides, k) # reload-base-anew' \
  '            # reload-base-anew' \
  -- mutation_check RE5 reload handed_keep || fail 'RE5 was not caught'
mutation_result RE5
prove_mutation 'RE6: a store through another address leaves what was read' src/compiler/ir/opt/reload.iyi \
  '        set(writes, n) unless n == k || apart?(place, other)' \
  '        set(writes, n) unless n == k || place.base != other.base || apart?(place, other)' \
  -- mutation_check RE6 reload walk_keep || fail 'RE6 was not caught'
mutation_result RE6
prove_mutation 'RE7: a place is what its first address says' src/compiler/ir/opt/reload.iyi \
  '      if known.disputed || known.cls != memory_class(address)  # reload-class' \
  '      if false # reload-class' \
  -- mutation_check RE7 reload two_things || fail 'RE7 was not caught'
mutation_result RE7
prove_mutation 'RE8: a word two kinds of object have says there is the rest of the first' src/compiler/ir/opt/reload.iyi \
  '      known.owner = nil if known.owner != owner(address, base) # reload-owner' \
  '      nil # reload-owner' \
  -- mutation_check RE8 reload beside || fail 'RE8 was not caught'
mutation_result RE8
prove_mutation 'RE9: the first of a row of structs says there is a second' src/compiler/ir/opt/reload.iyi \
  'source.struct? && gep.args.size > 2 && int_value(gep.args[1]) == 0_i64 ? source : nil # reload-row' \
  'source.struct? ? source : nil # reload-row' \
  -- mutation_check RE9 reload beside || fail 'RE9 was not caught'
mutation_result RE9
prove_mutation 'LB10: a question asked before the copy is taken for its opposite' src/compiler/ir/opt/bounds.iyi \
  'made.only << {pair[0], pair[1], never}' \
  'made.only << {pair[0], !pair[1], never}' \
  -- mutation_check LB10 bounds asked || fail 'LB10 was not caught'
mutation_result LB10
prove_mutation 'LB11: a question every turn asks stays in the copy' src/compiler/ir/opt/bounds.iyi \
  '    if outside_value?(value) && b != @header && int_value(value).nil? # bounds-asked-before' \
  '    if false # bounds-asked-before' \
  -- mutation_check LB11 bounds asked || fail 'LB11 was not caught'
mutation_result LB11
prove_mutation 'NF1: a number goes to the right and the order stays' src/compiler/ir/opt/simplify.iyi \
  '[inst.args[1], inst.args[0]] of Value, swap_pred(inst.aux_int))' \
  '[inst.args[1], inst.args[0]] of Value, inst.aux_int)' \
  -- mutation_check NF1 simplify number_first || fail 'NF1 was not caught'
mutation_result NF1
prove_mutation 'NF2: a sum said not to wrap is no number' src/compiler/ir/opt/fold.iyi \
  '  return nil unless (flags == 0_i64 || type.int?) && lhs.type == type # fold-flags' \
  '  return nil unless flags == 0_i64 && lhs.type == type # fold-flags' \
  -- mutation_check NF2 simplify number_first || fail 'NF2 was not caught'
mutation_result NF2
prove_mutation 'UR1: a result that is read is left out' src/compiler/ir/opt/deadfn.iyi \
  '    next if live.has_key?(fn) || read.has_key?(fn) # result-read' \
  '    next if live.has_key?(fn) # result-read' \
  -- mutation_check UR1 fixed-params unread || fail 'UR1 was not caught'
mutation_result UR1
prove_mutation 'UR2: what a function answers to a caller out of sight is left out' src/compiler/ir/opt/deadfn.iyi \
  '    next if live.has_key?(fn) || read.has_key?(fn) # result-read' \
  '    next if read.has_key?(fn) # result-read' \
  -- mutation_check UR2 fixed-params unread || fail 'UR2 was not caught'
mutation_result UR2
prove_mutation 'RZ1: any divisor is a mask of the bits under it' src/compiler/ir/opt/simplify.iyi \
  'return nil unless magnitude > 1_i64 && magnitude & (magnitude &- 1_i64) == 0_i64 # power-of-two-remainder' \
  'return nil unless magnitude > 1_i64 # power-of-two-remainder' \
  -- mutation_check RZ1 simplify remainder_zero_keep || fail 'RZ1 was not caught'
mutation_result RZ1
prove_mutation 'TH1: the head of a loop goes twice' src/compiler/ir/opt/thread.iyi \
  '    return if block.preds.any? { |p| @dom.dominates?(at, place(p)) } || branch.targets.any? { |t| t.loop_id != 0 || @dom.dominates?(place(t), at) } # thread-loop' \
  '    nil # thread-loop' \
  -- mutation_check TH1 thread known_keep || fail 'TH1 was not caught'
mutation_result TH1

prove_mutation 'TH2: a block that calls goes twice' src/compiler/ir/opt/thread.iyi \
  '        return false if count > THREAD_INSTS || inst.op == Op::Alloca || inst.op == Op::Call || inst.op == Op::VaArg || inst.op == Op::LandingPad # thread-copied' \
  '        return false if count > THREAD_INSTS || inst.op == Op::Alloca || inst.op == Op::VaArg || inst.op == Op::LandingPad # thread-copied' \
  -- mutation_check TH2 thread known_keep || fail 'TH2 was not caught'
mutation_result TH2

prove_mutation 'TH3: a value another block reads is made in the copies alone' src/compiler/ir/opt/thread.iyi \
  '        return false unless user.op == Op::Phi # thread-local-values' \
  '        next unless user.op == Op::Phi # thread-local-values' \
  -- mutation_check TH3 thread known_keep || fail 'TH3 was not caught'
mutation_result TH3

prove_mutation 'TH4: a side entered from elsewhere too says the answer' src/compiler/ir/opt/thread.iyi \
  '        next unless entry.preds.size == 1 && (entry.preds[0] == test || @copied[entry.preds[0]]? == test) # thread-one-way' \
  '        nil # thread-one-way' \
  -- mutation_check TH4 thread known_keep || fail 'TH4 was not caught'
mutation_result TH4

prove_mutation 'TH5: the way straight from a test is taken for the other side' src/compiler/ir/opt/thread.iyi \
  '    return pred.terminator.targets[0] == block if tested(pred) == cond # thread-direct' \
  '    return pred.terminator.targets[1] == block if tested(pred) == cond # thread-direct' \
  -- mutation_check TH5 thread known || fail 'TH5 was not caught'
mutation_result TH5

prove_mutation 'TH6: the two sides of the earlier test are exchanged' src/compiler/ir/opt/thread.iyi \
  '        return side == 0 if @dom.dominates?(place(entry), from)                                           # thread-side' \
  '        return side == 1 if @dom.dominates?(place(entry), from)                                           # thread-side' \
  -- mutation_check TH6 thread known || fail 'TH6 was not caught'
mutation_result TH6
prove_mutation 'TH7: a side entered from a block that never asked says the answer' src/compiler/ir/opt/thread.iyi \
  ' && (entry.preds[0] == test || @copied[entry.preds[0]]? == test)' \
  '' \
  -- mutation_check TH7 thread known || fail 'TH7 was not caught'
mutation_result TH7
prove_mutation 'TH8: what a copy knows holds for all behind the test' src/compiler/ir/opt/thread.iyi \
  '          next # thread-copy-alone
' \
  '          return side == 0 if @dom.dominates?(place(entry), from) # thread-copy-alone
' \
  -- mutation_check TH8 thread known || fail 'TH8 was not caught'
mutation_result TH8
prove_mutation 'FL1: the random functions see what a copy knows go too far' src/compiler/ir/opt/thread.iyi \
  '          next # thread-copy-alone
' \
  '          return side == 0 if @dom.dominates?(place(entry), from) # thread-copy-alone
' \
  -- flow_mutation_check FL1 thread || fail 'FL1 was not caught'
mutation_result FL1

prove_mutation 'RG1: work between the two compares is dropped' src/compiler/ir/opt/ifconv.iyi \
  '      next if second.nil? || inside.insts.size != 2 || inside.insts[0] != second.args[0] || inside.preds.size != 1 || inside.loop_id != 0 || inside == head || below == inside # range-only-test' \
  '      next if second.nil? || inside.preds.size != 1 || inside.loop_id != 0 || inside == head || below == inside # range-only-test' \
  -- mutation_check RG1 ifconv range_keep || fail 'RG1 was not caught'
mutation_result RG1
prove_mutation 'RG10: work before a test made earlier is dropped' src/compiler/ir/opt/ifconv.iyi \
  '      next if second.nil? || inside.insts.size != 2 || inside.insts[0] != second.args[0] || inside.preds.size != 1 || inside.loop_id != 0 || inside == head || below == inside # range-only-test' \
  '      next if second.nil? || inside.insts.size != 2 || inside.preds.size != 1 || inside.loop_id != 0 || inside == head || below == inside # range-only-test' \
  -- mutation_check RG10 ifconv range_keep || fail 'RG10 was not caught'
mutation_result RG10

prove_mutation 'RG2: the way above the range is taken for the way below' src/compiler/ir/opt/ifconv.iyi \
  '      next unless way_out(beyond, inside) == away && into != away # range-one-way-out' \
  '      nil # range-one-way-out' \
  -- mutation_check RG2 ifconv range_keep || fail 'RG2 was not caught'
mutation_result RG2

prove_mutation 'RG3: two compares from the same end are a range' src/compiler/ir/opt/ifconv.iyi \
  '      next if from.nil? || to.nil? || from[0] != to[0] || from[2] == to[2] || from[3] != to[3] # range-both-ends' \
  '      next if from.nil? || to.nil? || from[0] != to[0] || from[3] != to[3] # range-both-ends' \
  -- mutation_check RG3 ifconv range_keep || fail 'RG3 was not caught'
mutation_result RG3

prove_mutation 'RG4: a signed and an unsigned compare are a range' src/compiler/ir/opt/ifconv.iyi \
  '      next if from.nil? || to.nil? || from[0] != to[0] || from[2] == to[2] || from[3] != to[3] # range-both-ends' \
  '      next if from.nil? || to.nil? || from[0] != to[0] || from[2] == to[2] # range-both-ends' \
  -- mutation_check RG4 ifconv range_keep || fail 'RG4 was not caught'
mutation_result RG4

prove_mutation 'RG5: a range of nothing is one' src/compiler/ir/opt/ifconv.iyi \
  '      next unless from[3] ? low <= high : low.unsafe_to_u64 <= high.unsafe_to_u64 # range-not-empty' \
  '      nil # range-not-empty' \
  -- mutation_check RG5 ifconv range_keep || fail 'RG5 was not caught'
mutation_result RG5

prove_mutation 'RG6: the way out loses which compare failed' src/compiler/ir/opt/ifconv.iyi \
  '      next unless away.insts.all? { |phi| phi.op != Op::Phi || same_value?(phi.args[phi.targets.index(near).as(Int32)], phi.args[phi.targets.index(far).as(Int32)]) } # range-same-values' \
  '      nil # range-same-values' \
  -- mutation_check RG6 ifconv range_keep || fail 'RG6 was not caught'
mutation_result RG6

prove_mutation 'RG7: a bound past the last value starts over' src/compiler/ir/opt/ifconv.iyi \
  '    return nil if c == (signed ? 9223372036854775807_i64.unsafe_shr(64 - bits) : unsigned_value(bits, -1_i64).unsafe_to_i64) # range-bound-wraps' \
  '    nil # range-bound-wraps' \
  -- mutation_check RG7 ifconv range_keep || fail 'RG7 was not caught'
mutation_result RG7

prove_mutation 'RG8: a compare that failed says what one that held does' src/compiler/ir/opt/ifconv.iyi \
  '  order = 3_i64 - order unless sense                                                                # range-sense' \
  '  order = 3_i64 - order if sense                                                                # range-sense' \
  -- mutation_check RG8 ifconv range || fail 'RG8 was not caught'
mutation_result RG8
prove_mutation 'RG11: the second compare goes though another block reads it' src/compiler/ir/opt/ifconv.iyi \
  '      head.insts.insert(head.insts.size - 1, inside.insts[0]) if uses.use_count(inside.insts[0]) > 1 # range-asked-again' \
  '      nil # range-asked-again' \
  -- mutation_check RG11 ifconv range || fail 'RG11 was not caught'
mutation_result RG11
prove_mutation 'RG12: the least number of the upper half is told by a sum that overflows' src/compiler/ir/opt/ifconv.iyi \
  'c = c &+ 1_i64' 'c = c + 1_i64' \
  -- mutation_check RG12 ifconv range || fail 'RG12 was not caught'
mutation_result RG12
prove_mutation 'RG9: work on the way out is passed over' src/compiler/ir/opt/ifconv.iyi \
  'way.terminated? && empty_arm?(way, from) ?' \
  'way.terminated? && way.terminator.op == Op::Br ?' \
  -- mutation_check RG9 ifconv range_keep || fail 'RG9 was not caught'
mutation_result RG9

prove_mutation 'NO1: nothing less x is x' src/compiler/ir/opt/simplify.iyi \
  'kept = inst.args[1] if a == neutral && op != Op::Sub' \
  'kept = inst.args[1] if a == neutral' \
  -- mutation_check NO1 simplify overflow_neutral_keep || fail 'NO1 was not caught'
mutation_result NO1

prove_mutation 'NO2: a product with nothing is the other factor' src/compiler/ir/opt/simplify.iyi \
  'neutral = op == Op::Mul ? 1_i64 : 0_i64' \
  'neutral = 0_i64' \
  -- mutation_check NO2 simplify overflow_neutral || fail 'NO2 was not caught'
mutation_result NO2

prove_mutation 'IN1: a constant that settles a branch takes nothing off' src/compiler/ir/opt/inline.iyi \
  '      settled = settled + 4 if decides && call.args[k + 1].is_a?(Inst) && call.args[k + 1].as(Inst).op == Op::ConstInt # inline-settled-argument' \
  '      settled = settled + 0 if decides && call.args[k + 1].is_a?(Inst) && call.args[k + 1].as(Inst).op == Op::ConstInt # inline-settled-argument' \
  -- mutation_check IN1 inline settled_argument || fail 'IN1 was not caught'
mutation_result IN1

prove_mutation 'IN2: a constant nothing is decided by takes its share off' src/compiler/ir/opt/inline.iyi \
  '      settled = settled + 4 if decides && call.args[k + 1].is_a?(Inst) && call.args[k + 1].as(Inst).op == Op::ConstInt # inline-settled-argument' \
  '      settled = settled + 4 if call.args[k + 1].is_a?(Inst) && call.args[k + 1].as(Inst).op == Op::ConstInt # inline-settled-argument' \
  -- mutation_check IN2 inline settled_argument_keep || fail 'IN2 was not caught'
mutation_result IN2

prove_mutation 'ID1: a copy whose ranges meet is made by the call' src/compiler/ir/opt/idiom.iyi \
  '@builder.icmp(IntPredicate::ULE, @builder.sub(gap, bytes), room) # idiom-apart' \
  '@builder.icmp(IntPredicate::UGE, @builder.sub(gap, bytes), room) # idiom-apart' \
  -- mutation_check ID1 idiom copy_bytes || fail 'ID1 was not caught'
mutation_result ID1
prove_mutation 'ID2: a volatile load is a copy' src/compiler/ir/opt/idiom.iyi \
  '    !aux.volatile && aux.ordering == Ordering::NotAtomic' \
  '    aux.ordering == Ordering::NotAtomic' \
  -- mutation_check ID2 idiom copy_volatile_keep || fail 'ID2 was not caught'
mutation_result ID2
prove_mutation 'ID3: an atomic store is a copy' src/compiler/ir/opt/idiom.iyi \
  '    !aux.volatile && aux.ordering == Ordering::NotAtomic' \
  '    !aux.volatile' \
  -- mutation_check ID3 idiom copy_atomic_keep || fail 'ID3 was not caught'
mutation_result ID3
prove_mutation 'ID4: a word of two different bytes is a fill' src/compiler/ir/opt/idiom.iyi \
  '      return -1_i64 unless ((c.unsafe_shr((8 * k).to_u64)) & 255_i64) == low' \
  '      return low unless ((c.unsafe_shr((8 * k).to_u64)) & 255_i64) == low' \
  -- mutation_check ID4 idiom fill_nonuniform_keep || fail 'ID4 was not caught'
mutation_result ID4
prove_mutation 'ID5: the index read after the loop is no obstacle' src/compiler/ir/opt/idiom.iyi \
  '            return false unless block == leave && inst.op == Op::Phi && inst.targets[k] == header && arg == phi' \
  '            return true' \
  -- mutation_check ID5 idiom copy_index_used_keep || fail 'ID5 was not caught'
mutation_result ID5
prove_mutation 'ID6: a loop that starts past zero is a copy from zero' src/compiler/ir/opt/idiom.iyi \
  '    return unless int_value(from_pre) == 0_i64' \
  '    return if int_value(from_pre).nil?' \
  -- mutation_check ID6 idiom copy_start_keep || fail 'ID6 was not caught'
mutation_result ID6
prove_mutation 'ID7: an index that steps by two is a copy' src/compiler/ir/opt/idiom.iyi \
  '        return unless increment.nil? && inst == from_body && inst.args[0] == phi && int_value(inst.args[1]) == 1_i64' \
  '        return unless increment.nil? && inst == from_body && inst.args[0] == phi' \
  -- mutation_check ID7 idiom copy_step_keep || fail 'ID7 was not caught'
mutation_result ID7
prove_mutation 'ID8: a run of one element is made by the call' src/compiler/ir/opt/idiom.iyi \
  '@builder.icmp(IntPredicate::SGE, bound, @builder.const_int(phi.type, elements)) # idiom-long-run' \
  '@builder.icmp(IntPredicate::SGE, bound, @builder.const_int(phi.type, 1_i64)) # idiom-long-run' \
  -- mutation_check ID8 idiom fill_zero_words || fail 'ID8 was not caught'
mutation_result ID8
prove_mutation 'ID9: every run goes to the test of the call' src/compiler/ir/opt/idiom.iyi \
  '    elements = (min_bytes(size) + size - 1_i64) // size' \
  '    elements = 0_i64' \
  -- mutation_check ID9 idiom copy_words || fail 'ID9 was not caught'
mutation_result ID9
prove_mutation 'ID10: the loop of the memmove routine itself is a call of memmove' src/compiler/ir/opt/idiom.iyi \
  '  return false if fn.name == "memmove" || fn.name == "memset" # idiom-skip-routines' \
  '  nil # idiom-skip-routines' \
  -- mutation_check ID10 idiom copy_in_memmove_keep || fail 'ID10 was not caught'
mutation_result ID10
prove_mutation 'ID11: a copy of pointers is a copy of words' src/compiler/ir/opt/idiom.iyi \
  '  def element_size(t : IrType) : Int64
    if t.int?' \
  '  def element_size(t : IrType) : Int64
    return 8_i64 if t.pointer?
    if t.int?' \
  -- mutation_check ID11 idiom copy_pointer_keep || fail 'ID11 was not caught'
mutation_result ID11
prove_mutation 'ID12: a loop with a call in its body is a copy' src/compiler/ir/opt/idiom.iyi \
  '      else
        return
      end
    end
    return if increment.nil? || store.nil? || element.nil?' \
  '      else
        nil
      end
    end
    return if increment.nil? || store.nil? || element.nil?' \
  -- mutation_check ID12 idiom copy_call_keep || fail 'ID12 was not caught'
mutation_result ID12
prove_mutation 'ID13: a bound past the signed range is copied by the call' src/compiler/ir/opt/idiom.iyi \
  '    long = @builder.icmp(IntPredicate::SGE, bound, @builder.const_int(phi.type, elements)) # idiom-long-run' \
  '    long = @builder.icmp(IntPredicate::UGE, bound, @builder.const_int(phi.type, elements)) # idiom-long-run' \
  -- mutation_check ID13 idiom copy_unsigned || fail 'ID13 was not caught'
mutation_result ID13

prove_mutation 'ID18: a check that fails inside the copy is left out of it' src/compiler/ir/opt/idiom.iyi \
  '    return nil unless int_value(test.args[1]) == 9223372036854775807_i64.unsafe_shr(64 - phi.type.bits) # idiom-check-range' \
  '    nil # idiom-check-range' \
  -- mutation_check ID18 idiom copy_checked_keep || fail 'ID18 was not caught'
mutation_result ID18
prove_mutation 'ID14: a fill writes the byte one higher' src/compiler/ir/opt/idiom.iyi \
  '@builder.const_int(types.int8, fill)' \
  '@builder.const_int(types.int8, fill + 1_i64)' \
  -- mutation_check ID14 idiom fill_ones || fail 'ID14 was not caught'
mutation_result ID14
prove_mutation 'ID15: a copy of bytes between addresses of words is a call where registers hold sixteen' src/compiler/ir/opt/idiom.iyi \
  '    called = !copy || size >= 8_i64 || !wide_registers? || short                     # idiom-called' \
  '    called = true # idiom-called' \
  -- mutation_check ID15 idiom copy_bytes || fail 'ID15 was not caught'
mutation_result ID15

prove_mutation 'WC1: a number below zero is extended to 128 bits by zeros' src/compiler/ir/opt/fold.iyi \
  '    return b.const_wide(dest, op == Op::SExt && low < 0_i64 ? -1_i64 : 0_i64, low) # cast-wide-sign' \
  '    return b.const_wide(dest, 0_i64, low) # cast-wide-sign' \
  -- mutation_check WC1 simplify fold_cast || fail 'WC1 was not caught'
mutation_result WC1
prove_mutation 'ID21: a short copy of a known length has turns' src/compiler/ir/opt/idiom.iyi \
  '    short = wide_registers? && !known.nil? && known.as(Int64) <= written_out // size # idiom-written-out' \
  '    short = false # idiom-written-out' \
  -- mutation_check ID21 idiom copy_known || fail 'ID21 was not caught'
mutation_result ID21
prove_mutation 'ID22: a copy too long to be written out is the call' src/compiler/ir/opt/idiom.iyi \
  '    short = wide_registers? && !known.nil? && known.as(Int64) <= written_out // size # idiom-written-out' \
  '    short = wide_registers? && !known.nil? # idiom-written-out' \
  -- mutation_check ID22 idiom copy_known || fail 'ID22 was not caught'
mutation_result ID22

prove_mutation 'ID16: the last word of an unaligned copy ends one byte early' src/compiler/ir/opt/idiom.iyi \
  '@builder.sub(bytes, @builder.const_int(i64, 8_i64)) # idiom-last-word' \
  '@builder.sub(bytes, @builder.const_int(i64, 9_i64)) # idiom-last-word' \
  -- mutation_check ID16 idiom copy_bytes || fail 'ID16 was not caught'
mutation_result ID16

prove_mutation 'ID17: the index after an unaligned copy is not the count' src/compiler/ir/opt/idiom.iyi \
  '        patch_exit_phis(leave, header, tail, phi, bound) # idiom-exit-index' \
  '        patch_exit_phis(leave, header, tail, phi, last) # idiom-exit-index' \
  -- mutation_check ID17 idiom copy_exit_phi || fail 'ID17 was not caught'
mutation_result ID17
prove_mutation 'ID19: a run of 32 bytes goes a word at a time' src/compiler/ir/opt/idiom.iyi \
  '@builder.icmp(IntPredicate::SGE, far, @builder.const_int(i64, 0_i64)), wide, words) # idiom-wide-run' \
  '@builder.icmp(IntPredicate::SGT, far, @builder.const_int(i64, 0_i64)), wide, words) # idiom-wide-run' \
  -- mutation_check ID19 idiom copy_bytes || fail 'ID19 was not caught'
mutation_result ID19
prove_mutation 'ID20: bytes are copied a word at a time by a target without registers of sixteen, whatever their addresses' src/compiler/ir/opt/idiom.iyi \
  '          @builder.cond_br(aligned, done, words)' \
  '          @builder.cond_br(aligned, words, words)' \
  -- mutation_check ID20 idiom copy_bytes_words || fail 'ID20 was not caught'
mutation_result ID20
prove_mutation 'BD1: the bound of a constant is one past the constant' src/compiler/ir/opt/fold.iyi \
  '  when Op::ConstInt
    unsigned_value(bits, inst.aux_int)
  when Op::And' \
  '  when Op::ConstInt
    unsigned_value(bits, inst.aux_int) &+ 1_u64
  when Op::And' \
  -- mutation_check BD1 simplify fold_bounded || fail 'BD1 was not caught'
mutation_result BD1
prove_mutation 'BD2: a compare at the bound itself is settled' src/compiler/ir/opt/simplify.iyi \
  '    result = if pred == IntPredicate::UGT.value.to_i64 && k >= limit' \
  '    result = if pred == IntPredicate::UGT.value.to_i64 && k + 1_u64 >= limit' \
  -- mutation_check BD2 simplify fold_bounded_keep || fail 'BD2 was not caught'
mutation_result BD2
prove_mutation 'BD3: a signed compare is settled by a bound that reaches the sign' src/compiler/ir/opt/simplify.iyi \
  '      return nil if limit >= half # signed-bound' \
  '      nil # signed-bound' \
  -- mutation_check BD3 simplify fold_bounded_keep || fail 'BD3 was not caught'
mutation_result BD3
prove_mutation 'BD4: a sum that may wrap is bounded by the sum of the bounds' src/compiler/ir/opt/fold.iyi \
  '    return nil if b.nil? || a.as(UInt64) > all &- b.as(UInt64) # add-bound: the sum does not wrap' \
  '    return nil if b.nil? # add-bound: the sum does not wrap' \
  -- mutation_check BD4 simplify fold_bounded_keep || fail 'BD4 was not caught'
mutation_result BD4
prove_mutation 'BD5: a sign extension keeps a bound that reaches the sign' src/compiler/ir/opt/fold.iyi \
  '    return nil if a.nil? || a.as(UInt64).unsafe_shr(from.bits - 1) != 0_u64 # sext-bound: the sign is clear' \
  '    return nil if a.nil? # sext-bound: the sign is clear' \
  -- mutation_check BD5 simplify fold_bounded_keep || fail 'BD5 was not caught'
mutation_result BD5
prove_mutation 'BD6: the greatest remainder is two less than the divisor' src/compiler/ir/opt/fold.iyi \
  '    return divisor &- 1_u64 if inst.op == Op::URem # urem-bound' \
  '    return divisor &- 2_u64 if inst.op == Op::URem # urem-bound' \
  -- mutation_check BD6 simplify fold_bounded_keep || fail 'BD6 was not caught'
mutation_result BD6
prove_mutation 'BD7: a signed compare against a negative constant is settled the wrong way' src/compiler/ir/opt/simplify.iyi \
  '      return @builder.const_int(@mod.types.int1, greater ? 1_i64 : 0_i64) if negative' \
  '      return @builder.const_int(@mod.types.int1, greater ? 0_i64 : 1_i64) if negative' \
  -- mutation_check BD7 simplify fold_bounded || fail 'BD7 was not caught'
mutation_result BD7
prove_mutation 'DM1: a mask that clears a bit the truncation keeps is dropped' src/compiler/ir/opt/simplify.iyi \
  '(kept.as(Int64) & low) == low # mask-keeps-all' \
  '(kept.as(Int64) & low) != 0_i64 # mask-keeps-all' \
  -- mutation_check DM1 simplify drop_mask_keep || fail 'DM1 was not caught'
mutation_result DM1
prove_mutation 'FN1: a NaN a fold makes has its sign set, as x86-64 makes it' src/compiler/ir/opt/fold.iyi \
  '9221120237041090560_i64 : 2143289344_i64' \
  '-2251799813685248_i64 : 2143289344_i64' \
  -- mutation_check FN1 simplify fold_nan || fail 'FN1 was not caught'
mutation_result FN1
prove_mutation 'NS1: a NaN a single fold makes has its sign set' src/compiler/ir/opt/fold.iyi \
  '2143289344_i64' \
  '4290772992_i64' \
  -- mutation_check NS1 simplify fold_nan_single || fail 'NS1 was not caught'
mutation_result NS1
prove_mutation 'NS2: a whole number made a single goes through a double' src/compiler/ir/opt/fold.iyi \
  'signed.to_f32.to_f64 : signed.to_f64 # sitofp-once' \
  'signed.to_f64 : signed.to_f64 # sitofp-once' \
  -- mutation_check NS2 simplify fold_nan_single || fail 'NS2 was not caught'
mutation_result NS2
prove_mutation 'FO2: an unsigned add of zero carries' src/compiler/ir/opt/fold.iyi \
  '      return {value, uv < ua}' \
  '      return {value, uv <= ua}' \
  -- mutation_check FO2 simplify fold_overflow_const || fail 'FO2 was not caught'
mutation_result FO2
prove_mutation 'FO3: a narrow signed result that fits is taken to overflow' src/compiler/ir/opt/fold.iyi \
  '  fits = signed ? stored == exact : unsigned_value(bits, stored).unsafe_to_i64 == exact' \
  '  fits = signed ? false : unsigned_value(bits, stored).unsafe_to_i64 == exact' \
  -- mutation_check FO3 simplify fold_overflow_const || fail 'FO3 was not caught'
mutation_result FO3
prove_mutation 'FO4: the exact product of two unsigned 32-bit constants is made with an overflow check of its own' src/compiler/ir/opt/fold.iyi \
  'a &* c) # overflow-exact-product' \
  'a * c) # overflow-exact-product' \
  -- mutation_check FO4 simplify fold_overflow_const || fail 'FO4 was not caught'
mutation_result FO4
prove_mutation 'SZ2: a length short of the slot' src/compiler/ir/opt/sroa.iyi \
  'address.base.nil? && address.offset == expected # mutation SZ-len' \
  'address.base.nil? && address.offset <= expected # mutation SZ-len' \
  -- mutation_check SZ2 sroa memset_sizeof_short || fail 'SZ2 was not caught'
mutation_result SZ2
prove_mutation 'SZ3: a length from a base' src/compiler/ir/opt/sroa.iyi \
  'address.base.nil? && address.offset == expected # mutation SZ-len' \
  'address.offset == expected # mutation SZ-len' \
  -- mutation_check SZ3 sroa memset_sizeof_based || fail 'SZ3 was not caught'
mutation_result SZ3
prove_mutation 'SZ4: a volatile memset of a sized slot' src/compiler/ir/opt/sroa.iyi \
  'size_is?(mod, inst.args[2], mod.layout.alloc_size(slot.type)) && const_int?(inst.args[3], 0_i64)' \
  'size_is?(mod, inst.args[2], mod.layout.alloc_size(slot.type)) && true' \
  -- mutation_check SZ4 sroa memset_sizeof_volatile || fail 'SZ4 was not caught'
mutation_result SZ4
prove_mutation 'SZ5: a fill that is not zero' src/compiler/ir/opt/sroa.iyi \
  'id == IntrinsicId::Memset && use.index == 0 && inst.args.size == 4 && const_int?(inst.args[1], 0_i64) &&' \
  'id == IntrinsicId::Memset && use.index == 0 && inst.args.size == 4 &&' \
  -- mutation_check SZ5 sroa memset_sizeof_fill || fail 'SZ5 was not caught'
mutation_result SZ5
prove_mutation 'SZ6: a volatile memcpy of sized slots' src/compiler/ir/opt/sroa.iyi \
  'const_int?(inst.args[3], 0_i64)
          other = inst.args' \
  'true
          other = inst.args' \
  -- mutation_check SZ6 sroa memcpy_sizeof_volatile || fail 'SZ6 was not caught'
mutation_result SZ6
prove_mutation 'SZ7: a zeroed union area with a whole-object operation' src/compiler/ir/opt/sroa.iyi \
  '    slot.valid = false if slot.bulk
' \
  '    nil
' \
  -- mutation_check SZ7 sroa memset_sizeof_union || fail 'SZ7 was not caught'
mutation_result SZ7
prove_mutation 'PD1: a padding store that reaches into a field' src/compiler/ir/opt/sroa.iyi \
  'return false if start < range[0] + range[1] && range[0] < start + size # padding-overlap' \
  'return false if false # padding-overlap' \
  -- mutation_check PD1 sroa padding_into_field || fail 'PD1 was not caught'
mutation_result PD1
prove_mutation 'PD2: a padding store past the end of the slot' src/compiler/ir/opt/sroa.iyi \
  'return false if size <= 0_i64 || start + size > mod.layout.alloc_size(slot.type)' \
  'return false if size <= 0_i64' \
  -- mutation_check PD2 sroa padding_past_end || fail 'PD2 was not caught'
mutation_result PD2
prove_mutation 'PD3: a volatile store in the padding' src/compiler/ir/opt/sroa.iyi \
  'return false unless user.op == Op::Store && use.index == 1 && user.args.size == 2 && ordinary?(user)' \
  'return false unless user.op == Op::Store && use.index == 1 && user.args.size == 2' \
  -- mutation_check PD3 sroa padding_volatile || fail 'PD3 was not caught'
mutation_result PD3
prove_mutation 'M9: address-taken roots' src/compiler/ir/opt/deadfn.iyi \
  '            note_address(value, live, work, seen) # mutation S6-address: keep address-taken functions' \
  '            nil # mutation S6-address: keep address-taken functions' \
  -- mutation_check M9 deadfn roots || fail 'M9 was not caught'
mutation_result M9
prove_mutation 'M9E: a constant expression names its operand' src/compiler/ir/opt/effects.iyi \
  '  when Op::FunctionAddr, Op::GlobalAddr, Op::ConstExpr, Op::ConstAggregate # mutation S6-names: the constants that hold names' \
  '  when Op::FunctionAddr, Op::GlobalAddr, Op::ConstAggregate # mutation S6-names: the constants that hold names' \
  -- mutation_check M9E deadfn nested_constant_keep || fail 'M9E was not caught'
mutation_result M9E
prove_mutation 'M9A: a constant aggregate names its elements' src/compiler/ir/opt/effects.iyi \
  '  when Op::FunctionAddr, Op::GlobalAddr, Op::ConstExpr, Op::ConstAggregate # mutation S6-names: the constants that hold names' \
  '  when Op::FunctionAddr, Op::GlobalAddr, Op::ConstExpr # mutation S6-names: the constants that hold names' \
  -- mutation_check M9A deadfn nested_constant_keep || fail 'M9A was not caught'
mutation_result M9A
prove_mutation 'M10: callees before callers' src/compiler/ir/opt/callgraph.iyi \
  '          pending[own] = pending[own] + 1 # mutation S6-order: caller waits for callee' \
  '          pending[own] = pending[own] + 0 # mutation S6-order: caller waits for callee' \
  -- mutation_check M10 inline bottom_up || fail 'M10 was not caught'
mutation_result M10
prove_mutation 'M11: mutable globals are not constants' src/compiler/ir/opt/simplify.iyi \
  '    return nil unless global.constant # mutation S8-global: only immutable globals fold' \
  '    return nil if false # mutation S8-global: only immutable globals fold' \
  -- mutation_check M11 simplify constant_global_keep || fail 'M11 was not caught'
mutation_result M11
prove_mutation 'R3M1: a known incoming takes the opposite successor' src/compiler/ir/opt/cfg_simplify.iyi \
  '    target = ((bit ^ parity) == 1) ? term.targets[0] : term.targets[1]' \
  '    target = ((bit ^ parity) == 1) ? term.targets[1] : term.targets[0] # mutation R3-opposite: the wrong successor' \
  -- mutation_check R3M1 cfg-simplify thread_and || fail 'R3M1 was not caught'
mutation_result R3M1
prove_mutation 'R3M2: a successor takes a second incoming from one predecessor' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return false if fterm.targets.any? { |t| t == target }' \
  '    nil # mutation R3-I3: the shared-successor refusal is dropped' \
  -- mutation_check R3M2 cfg-simplify thread_shared_succ || fail 'R3M2 was not caught'
mutation_result R3M2
prove_mutation 'R3M3: only constant incomings are known' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return -1 unless from.preds.size == 1' \
  '    return -1 # mutation R3-constants: the predecessor branch is not used' \
  -- mutation_check R3M3 cfg-simplify thread_and || fail 'R3M3 was not caught'
mutation_result R3M3
prove_mutation 'R3M4: xor wrappers do not invert the test' src/compiler/ir/opt/cfg_simplify.iyi \
  '      parity = 1 - parity if inst.op == Op::Xor' \
  '      nil # mutation R3-parity: the inversion of a xor wrapper is ignored' \
  -- mutation_check R3M4 cfg-simplify thread_inverted || fail 'R3M4 was not caught'
mutation_result R3M4
prove_mutation 'R3M5: the test value may have uses outside the test' src/compiler/ir/opt/cfg_simplify.iyi \
  '      return false unless du.use_count(block.insts[i]) == 1' \
  '      nil # mutation R3-use: a use outside the test is allowed' \
  -- mutation_check R3M5 cfg-simplify thread_phi_used_elsewhere || fail 'R3M5 was not caught'
mutation_result R3M5
prove_mutation 'R3M6: other instructions may sit in the test' src/compiler/ir/opt/cfg_simplify.iyi \
  '      return -1 unless cur == inst && bool_wrapper?(inst)' \
  '      if cur != inst
        i = i - 1
        next # mutation R3-shape: other instructions are skipped
      end
      return -1 unless bool_wrapper?(inst)' \
  -- mutation_check R3M6 cfg-simplify thread_side_effect || fail 'R3M6 was not caught'
mutation_result R3M6
prove_mutation 'R3M7: a block with a second phi is a test' src/compiler/ir/opt/cfg_simplify.iyi \
  '      return -1 unless cur == inst && bool_wrapper?(inst)' \
  '      if cur != inst
        i = i - 1
        next # mutation R3-shape: a second phi is skipped
      end
      return -1 unless bool_wrapper?(inst)' \
  -- mutation_check R3M7 cfg-simplify thread_two_phis || fail 'R3M7 was not caught'
mutation_result R3M7
prove_mutation 'R3M8: a successor with an i1 phi may gain an incoming' src/compiler/ir/opt/cfg_simplify.iyi \
  '      return false if phi.type.int? && phi.type.bits == 1' \
  '      nil # mutation R3-boolphi: an i1 phi may gain an incoming' \
  -- mutation_check R3M8 cfg-simplify thread_into_bool_phi || fail 'R3M8 was not caught'
mutation_result R3M8
prove_mutation 'R3M9: a predecessor with two edges to the block is threaded' src/compiler/ir/opt/cfg_simplify.iyi \
  '  count == 1 ? slot : -1' \
  '  slot # mutation R3-edges: several edges to the block are not refused' \
  -- mutation_check R3M9 cfg-simplify thread_switch_edges || fail 'R3M9 was not caught'
mutation_result R3M9
prove_mutation 'R3M10: an edge may become a self edge' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return false if target == block || target == from' \
  '    return false if target == block # mutation R3-self: a self edge is allowed' \
  -- mutation_check R3M10 cfg-simplify thread_self_edge || fail 'R3M10 was not caught'
mutation_result R3M10
prove_mutation 'R3M11: a loop header is a test (back edge)' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return false if loop_header?(block) # mutation R3-header: a loop header is no test' \
  '    nil # mutation R3-header: a loop header is no test' \
  -- mutation_check R3M11 cfg-simplify thread_loop_header || fail 'R3M11 was not caught'
mutation_result R3M11
prove_mutation 'R3M12: a loop header is a test (entry edge)' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return false if loop_header?(block) # mutation R3-header: a loop header is no test' \
  '    nil # mutation R3-header: a loop header is no test' \
  -- mutation_check R3M12 cfg-simplify thread_loop_header_entry || fail 'R3M12 was not caught'
mutation_result R3M12
prove_mutation 'R3M13: a loop header is a test (licm after cfg-simplify)' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return false if loop_header?(block) # mutation R3-header: a loop header is no test' \
  '    nil # mutation R3-header: a loop header is no test' \
  -- mutation_check R3M13 cfg-simplify,licm thread_loop_header_licm cfg-simplify || fail 'R3M13 was not caught'
mutation_result R3M13
prove_mutation 'R3M14: a value the branch before the edge decided is written as its opposite' src/compiler/ir/opt/cfg_simplify.iyi \
  'new_inst(Op::ConstInt, phi.type, [] of Value, bit.to_i64) # known-incoming-constant' \
  'new_inst(Op::ConstInt, phi.type, [] of Value, (1 - bit).to_i64) # known-incoming-constant' \
  -- mutation_check R3M14 cfg-simplify thread_or_chain || fail 'R3M14 was not caught'
mutation_result R3M14
prove_mutation 'R3M15: a test handed on to the next test is never a constant' src/compiler/ir/opt/cfg_simplify.iyi \
  '    named = name_known_values' \
  '    named = false' \
  -- mutation_check R3M15 cfg-simplify thread_or_chain || fail 'R3M15 was not caught'
mutation_result R3M15
prove_mutation 'M12: stores invalidate earlier loads' src/compiler/ir/opt/cse.iyi \
  '        advance_versions(inst, versions) # mutation CSE-store: invalidate loads at each store' \
  '        nil # mutation CSE-store: invalidate loads at each store' \
  -- mutation_check M12 cse store_clobber_keep || fail 'M12 was not caught'
mutation_result M12
prove_mutation 'M13: opaque accesses cannot be merged' src/compiler/ir/opt/cse.iyi \
  '      if opaque?(inst) || marking_read?(inst) # mutation CSE-opaque: preserve opaque operations' \
  '      if false # mutation CSE-opaque: preserve opaque operations' \
  -- mutation_check M13 cse opaque_keep || fail 'M13 was not caught'
mutation_result M13
prove_mutation 'R2a: a constant reaches the flag only through its operands' src/compiler/ir/opt/cse.iyi \
  '    return false unless constant_node?(value) # mutation R2-root: only a constant that reaches the flag is a root' \
  '    return true if value.as(Inst).op == Op::ConstExpr # mutation R2-root: only a constant that reaches the flag is a root' \
  -- mutation_check R2a cse string_literal_loads || fail 'R2a was not caught'
mutation_result R2a
prove_mutation 'R2b: an escaping address falls back to every returned value' src/compiler/ir/opt/cse.iyi \
  '    return unless @escaped # mutation R2-escape: the fallback runs only when the address escapes' \
  '    return unless false # mutation R2-escape: the fallback runs only when the address escapes' \
  -- mutation_check R2b cse marking_flag_kept || fail 'R2b was not caught'
mutation_result R2b
prove_mutation 'R2c: a read of the zeroed object ends the window' src/compiler/ir/opt/cse.iyi \
  '    return false if reads_memory?(inst) # mutation R2-read: a read of the zeroed object ends the window' \
  '    return false if false # mutation R2-read: a read of the zeroed object ends the window' \
  -- mutation_check R2c cse memset_live || fail 'R2c was not caught'
mutation_result R2c
prove_mutation 'R5a: an address escaping another function is ignored' src/compiler/ir/opt/cse.iyi \
  '    @escaped = !@contained # mutation R5-module: an address escaping any function opens every function' \
  '    @escaped = false # mutation R5-module: an address escaping any function opens every function' \
  -- mutation_check R5a cse marking_address_stored_keep || fail 'R5a was not caught'
mutation_result R5a
prove_mutation 'R5b: the module check misses a function whose address escapes' src/compiler/ir/opt/cse.iyi \
  '    return false if flow.escaped' \
  '    nil # mutation R5-scan: a function whose address escapes is not seen' \
  -- mutation_check R5b cse marking_address_stored_keep || fail 'R5b was not caught'
mutation_result R5b
prove_mutation 'R5c: the module check misses an initializer holding the address' src/compiler/ir/opt/cse.iyi \
  '      return false if roots.root?(init)' \
  '      nil # mutation R5-init: an initializer holding the address is not seen' \
  -- mutation_check R5c cse marking_address_initializer_keep || fail 'R5c was not caught'
mutation_result R5c
prove_mutation 'R5d: an escaped address never arrives as a parameter' src/compiler/ir/opt/cse.iyi \
  '    return true if @escaped && pointer.is_a?(Param) # mutation R5-param: an escaped address may arrive as a parameter' \
  '    return true if false # mutation R5-param: an escaped address may arrive as a parameter' \
  -- mutation_check R5d cse marking_address_param_keep || fail 'R5d was not caught'
mutation_result R5d
prove_mutation 'M14: a fact belongs only to its own successor' src/compiler/ir/opt/prove.iyi \
  '        truth = @cfg.index(term.targets[0]) == block # mutation M14: opposite successor fact' \
  '        truth = @cfg.index(term.targets[0]) != block # mutation M14: opposite successor fact' \
  -- mutation_check M14 prove edge_relation || fail 'M14 was not caught'
mutation_result M14
prove_mutation 'M15: induction bound is not one too wide' src/compiler/ir/opt/prove.iyi \
  '        return upper + step if add_fits?(upper, step, lo, hi) # mutation M15: widen induction range' \
  '        return upper + step + 1_i64 if add_fits?(upper, step, lo, hi - 1_i64) # mutation M15: widen induction range' \
  -- mutation_check M15 prove bounded_exit || fail 'M15 was not caught'
mutation_result M15
prove_mutation 'CFS1: a test whose arms lead to different blocks is dropped' src/compiler/ir/opt/cfg_simplify.iyi \
  '      if first == forwarded_to(term.targets[1]) && first != block' \
  '      if true && first != block' \
  -- mutation_check CFS1 cfg-simplify forwarded_arms_phi_keep || fail 'CFS1 was not caught'
mutation_result CFS1
prove_mutation 'NW1: a sum that may pass the top of its type carries nsw' src/compiler/ir/opt/prove.iyi \
  '      add_fits?(x.lo, y.lo, lo, hi) && add_fits?(x.hi, y.hi, lo, hi) # prove-no-wrap' \
  '      add_fits?(x.lo, y.lo, lo, hi) # prove-no-wrap' \
  -- mutation_check NW1 prove nsw_range_keep || fail 'NW1 was not caught'
mutation_result NW1
prove_mutation 'NW3: a difference that may pass the top of its type carries nsw' src/compiler/ir/opt/prove.iyi \
  '      sub_fits?(x.lo, y.hi, lo, hi) && sub_fits?(x.hi, y.lo, lo, hi)' \
  '      sub_fits?(x.lo, y.hi, lo, hi)' \
  -- mutation_check NW3 prove nsw_range_keep || fail 'NW3 was not caught'
mutation_result NW3
prove_mutation 'NW4: an unsigned sum that passes the signed top carries nsw' src/compiler/ir/opt/prove.iyi \
  'if inst.aux.as(IntrinsicAux).id == IntrinsicId::UAddOverflow && sum_fits?(true, inst.args[0], inst.args[1])' \
  'if inst.aux.as(IntrinsicAux).id == IntrinsicId::UAddOverflow' \
  -- mutation_check NW4 prove nsw_unsigned || fail 'NW4 was not caught'
mutation_result NW4
prove_mutation 'SW1: a chain of two tests is a switch' src/compiler/ir/opt/switch.iyi \
  '  return false unless chain.links.size >= 3' \
  '  return false unless chain.links.size >= 2' \
  -- mutation_check SW1 switch chain_to_switch_keep || fail 'SW1 was not caught'
mutation_result SW1
prove_mutation 'SW2: an arm of two tests may read another value from each' src/compiler/ir/opt/switch.iyi \
  '    return false if known.nil? || known != int_value(second) # chain-phis-alike' \
  '    nil # chain-phis-alike' \
  -- mutation_check SW2 switch chain_to_switch_keep || fail 'SW2 was not caught'
mutation_result SW2
prove_mutation 'SW8: a constant tested twice goes to its second arm' src/compiler/ir/opt/switch.iyi \
  '    if seen_values.includes?(next_link.constant)      # chain-constant-again' \
  '    if false # chain-constant-again' \
  -- mutation_check SW8 switch chain_again || fail 'SW8 was not caught'
mutation_result SW8
prove_mutation 'SW9: what stops a chain begins none' src/compiler/ir/opt/switch.iyi \
  '      heads << stop if continues_chain?(stop, link) && !heads.includes?(stop) # chain-behind-a-chain' \
  '      nil # chain-behind-a-chain' \
  -- mutation_check SW9 switch chain_again || fail 'SW9 was not caught'
mutation_result SW9
prove_mutation 'SW10: a test is settled whatever the end reads for its constant' src/compiler/ir/opt/switch.iyi \
  '    return arm_from == from || reads_alike?(arm, arm_from, from) if block == arm # settled-reads-alike' \
  '    return true if block == arm # settled-reads-alike' \
  -- mutation_check SW10 switch settled_keep || fail 'SW10 was not caught'
mutation_result SW10
prove_mutation 'SW11: a test is settled past work done behind it' src/compiler/ir/opt/switch.iyi \
  '    return false unless block.insts.all? { |inst| inst == block.insts[-1] || pure?(inst) } # settled-quiet' \
  '    nil # settled-quiet' \
  -- mutation_check SW11 switch settled_keep || fail 'SW11 was not caught'
mutation_result SW11
prove_mutation 'SW12: the ways of the end are exchanged' src/compiler/ir/opt/switch.iyi \
  '      block = block.terminator.targets[way == 0_i64 ? 1 : 0] # settled-way' \
  '      block = block.terminator.targets[way == 0_i64 ? 0 : 1] # settled-way' \
  -- mutation_check SW12 switch settled_keep || fail 'SW12 was not caught'
mutation_result SW12
prove_mutation 'SW14: a test met again sees the constant of one that went' src/compiler/ir/opt/switch.iyi \
  '      chain.again.each { |from| drop_test(mod, from) } # settled-again' \
  '      nil # settled-again' \
  -- mutation_check SW14 switch settled || fail 'SW14 was not caught'
mutation_result SW14
prove_mutation 'SW15: a way that comes round to the tests settles them' src/compiler/ir/opt/switch.iyi \
  '    return false if chain.from.includes?(block) || chain.again.includes?(block)  # settled-not-round' \
  '    nil # settled-not-round' \
  -- mutation_check SW15 switch settled_keep || fail 'SW15 was not caught'
mutation_result SW15
prove_mutation 'SW13: settled tests go where a table is left' src/compiler/ir/opt/switch.iyi \
  '  chain.links.size - settled.size < 4 ? settled : [] of Int32 # settled-few-left' \
  '  settled # settled-few-left' \
  -- mutation_check SW13 switch settled_table || fail 'SW13 was not caught'
mutation_result SW13
prove_mutation 'SW3: a chain test read elsewhere is a switch case' src/compiler/ir/opt/switch.iyi \
  '    break unless (uses[next_link.compare]? || 0) == 1 # a chain test read elsewhere stays' \
  '    break unless true # a chain test read elsewhere stays' \
  -- mutation_check SW3 switch chain_to_switch_keep || fail 'SW3 was not caught'
mutation_result SW3
prove_mutation 'SW4: an open default over a range with holes is arithmetic' src/compiler/ir/opt/switch.iyi \
  '  return false if default_open && span != count.to_i64' \
  '  return false if false && span != count.to_i64' \
  -- mutation_check SW4 switch constant_linear_keep || fail 'SW4 was not caught'
mutation_result SW4
prove_mutation 'SW5: a line through the first two points is taken without checking the rest' src/compiler/ir/opt/switch.iyi \
  '    return nil unless canonical(bits, slope &* xs[k] &+ offset) == ys[k]' \
  '    return nil unless true || canonical(bits, slope &* xs[k] &+ offset) == ys[k]' \
  -- mutation_check SW5 switch constant_linear_keep || fail 'SW5 was not caught'
mutation_result SW5
prove_mutation 'SW6: the slope of a line is its first difference' src/compiler/ir/opt/switch.iyi \
  '  slope = dx == -1_i64 ? 0_i64 &- dy : dy // dx' \
  '  slope = dx == -1_i64 ? 0_i64 &- dy : dy' \
  -- mutation_check SW6 switch constant_linear || fail 'SW6 was not caught'
mutation_result SW6
prove_mutation 'SW7: the chain is made from any of its tests' src/compiler/ir/opt/switch.iyi \
  '    next if continues_chain?(block, candidate.as(CompareLink)) #' \
  '    next if false && continues_chain?(block, candidate.as(CompareLink)) #' \
  -- mutation_check SW7 switch chain_to_switch || fail 'SW7 was not caught'
mutation_result SW7
prove_mutation 'WR1: a volatile word is part of a run' src/compiler/ir/opt/idiom.iyi \
  '  !inst.aux.as(MemAux).volatile && inst.aux.as(MemAux).ordering == Ordering::NotAtomic # word-run-plain' \
  '  inst.aux.as(MemAux).ordering == Ordering::NotAtomic # word-run-plain' \
  -- mutation_check WR1 idiom word_run_keep || fail 'WR1 was not caught'
mutation_result WR1
prove_mutation 'WR2: words that change places are a run' src/compiler/ir/opt/idiom.iyi \
  '    return false unless stores[k].args[0] == loads[k] && reads[loads[k]] == 1 # word-run-order' \
  '    return false unless loads.any? { |load| load == stores[k].args[0] } && reads[loads[k]] == 1 # word-run-order' \
  -- mutation_check WR2 idiom word_run_keep || fail 'WR2 was not caught'
mutation_result WR2
prove_mutation 'WR3: a word read again is still moved unseen' src/compiler/ir/opt/idiom.iyi \
  'stores[k].args[0] == loads[k] && reads[loads[k]] == 1 # word-run-order' \
  'stores[k].args[0] == loads[k] # word-run-order' \
  -- mutation_check WR3 idiom word_run_keep || fail 'WR3 was not caught'
mutation_result WR3
prove_mutation 'WR4: a gap in the source is filled' src/compiler/ir/opt/idiom.iyi \
  '    return false unless source[0] == from[0] && source[1] == from[1] + 8_i64 * k.to_i64 # word-run-consecutive' \
  '    return false unless source[0] == from[0] # word-run-consecutive' \
  -- mutation_check WR4 idiom word_run_keep || fail 'WR4 was not caught'
mutation_result WR4
prove_mutation 'WR5: any function moves its words as one' src/compiler/ir/opt/idiom.iyi \
  'run_word_runs(mod, fn) if fn.name == "memcpy" ' \
  'run_word_runs(mod, fn) if fn.name.includes?("memcpy") ' \
  -- mutation_check WR5 idiom word_run_keep || fail 'WR5 was not caught'
mutation_result WR5
prove_mutation 'EN1: an entry that calls twice is written at its call' src/compiler/ir/opt/entry.iyi \
  '        return false if last.args.size != 1 || @calls != 1 # entry-one-call' \
  '        return false if last.args.size != 1 # entry-one-call' \
  -- mutation_check EN1 entry keep || fail 'EN1 was not caught'
mutation_result EN1
prove_mutation 'EN2: an entry that counts is written at its call' src/compiler/ir/opt/entry.iyi \
  '      return false if @given.nil? # entry-touches-memory' \
  '      nil # entry-touches-memory' \
  -- mutation_check EN2 entry keep || fail 'EN2 was not caught'
mutation_result EN2
prove_mutation 'EN3: an unknown way is the second one' src/compiler/ir/opt/entry.iyi \
  '        return false if way.nil? # entry-way-known' \
  '        nil # entry-way-known' \
  -- mutation_check EN3 entry keep || fail 'EN3 was not caught'
mutation_result EN3
prove_mutation 'EN4: the ways of a known test are exchanged' src/compiler/ir/opt/entry.iyi \
  'last.targets[way == 0_i64 ? 1 : 0]' \
  'last.targets[way == 0_i64 ? 0 : 1]' \
  -- mutation_check EN4 entry constant || fail 'EN4 was not caught'
mutation_result EN4
prove_mutation 'EN5: a result is not replaced in a phi' src/compiler/ir/opt/entry.iyi \
  '          inst.args[k] = result # entry-result' \
  '          inst.args[k] = result unless inst.op == Op::Phi # entry-result' \
  -- mutation_check EN5 entry constant || fail 'EN5 was not caught'
mutation_result EN5
prove_mutation 'EN6: the first way in answers every phi' src/compiler/ir/opt/entry.iyi \
  '      if pred == from
' \
  '      if true
' \
  -- mutation_check EN6 entry constant || fail 'EN6 was not caught'
mutation_result EN6
prove_mutation 'EN8: the word before an object may be below zero' src/compiler/ir/opt/entry.iyi \
  '      inst.aux_int == 0_i64 ? args[0] : @builder.const_int(inst.type, 0_i64) # entry-difference' \
  '      inst.aux_int == 0_i64 ? args[0] : @builder.const_int(inst.type, 1_i64) # entry-difference' \
  -- mutation_check EN8 entry headed || fail 'EN8 was not caught'
mutation_result EN8
prove_mutation 'EN10: the number is written over the lower half' src/compiler/ir/opt/entry.iyi \
  '@builder.const_int(less.type, 4_i64 - bytes)]' \
  '@builder.const_int(less.type, 0_i64 - bytes)]' \
  -- mutation_check EN10 entry headed || fail 'EN10 was not caught'
mutation_result EN10
prove_mutation 'EN9: a word is put together at the call' src/compiler/ir/opt/entry.iyi \
  '        return @left.size <= ENTRY_LEFT # entry-left' \
  '        return true # entry-left' \
  -- mutation_check EN9 entry headed_keep || fail 'EN9 was not caught'
mutation_result EN9
prove_mutation 'EN7: the entries are written out before escape analysis' src/compiler/ir/opt/pipeline.iyi \
  '   PassId::Escape, PassId::BarrierStack, PassId::Sroa,' \
  '   PassId::Entry, PassId::Escape, PassId::BarrierStack, PassId::Sroa,' \
  -- mutation_check EN7 release entry_after_escape || fail 'EN7 was not caught'
mutation_result EN7
prove_mutation 'SS1: one write of a part ends the need for the whole' src/compiler/ir/opt/stack_share.iyi \
  '        whole = parts[access.slot] == all_parts(size) # stack-share-whole' \
  '        whole = true # stack-share-whole' \
  -- mutation_check SS1 stack-share part_written_keep || fail 'SS1 was not caught'
mutation_result SS1
prove_mutation 'SS2: a read between two part writes does not count' src/compiler/ir/opt/stack_share.iyi \
  '        parts[access.slot] = 0_u64 # stack-share-read-between' \
  '        nil # stack-share-read-between' \
  -- mutation_check SS2 stack-share part_written_keep || fail 'SS2 was not caught'
mutation_result SS2
prove_mutation 'SS3: an alloca whose address is not followed shares' src/compiler/ir/opt/stack_share.iyi \
  '      order << k if @slots[k].private_use # stack-share-private' \
  '      order << k # stack-share-private' \
  -- mutation_check SS3 stack-share followed_keep || fail 'SS3 was not caught'
mutation_result SS3
prove_mutation 'SS4: allocas needed at the same time share' src/compiler/ir/opt/stack_share.iyi \
  '        break unless set?(crowds[group], slot) || meets?(@rivals[slot], members[group]) # stack-share-rivals' \
  '        break # stack-share-rivals' \
  -- mutation_check SS4 stack-share both_live_keep || fail 'SS4 was not caught'
mutation_result SS4
prove_mutation 'SS5: the source of a copy is not read' src/compiler/ir/opt/stack_share.iyi \
  '      note(b, at, address, k == 0, size, source) #' \
  '      note(b, at, address, true, size, source) #' \
  -- mutation_check SS5 stack-share one_instruction || fail 'SS5 was not caught'
mutation_result SS5
prove_mutation 'SS6: the slot keeps the alignment of its first alloca' src/compiler/ir/opt/stack_share.iyi \
  '        aligns[group] = @slots[slot].align if aligns[group] < @slots[slot].align # stack-share-align' \
  '        nil # stack-share-align' \
  -- mutation_check SS6 stack-share alignment || fail 'SS6 was not caught'
mutation_result SS6
prove_mutation 'SS7: a function a call returns to twice shares' src/compiler/ir/opt/stack_share.iyi \
  '        return false if returns_twice_call?(inst) # stack-share-returns-twice' \
  '        nil # stack-share-returns-twice' \
  -- mutation_check SS7 stack-share returns_twice_keep || fail 'SS7 was not caught'
mutation_result SS7
prove_mutation 'SS8: a stored address counts as a write to the alloca' src/compiler/ir/opt/stack_share.iyi \
  '            if k == 1 && plain?(inst) # stack-share-stored-address' \
  '            if plain?(inst) # stack-share-stored-address' \
  -- mutation_check SS8 stack-share followed_keep || fail 'SS8 was not caught'
mutation_result SS8
prove_mutation 'SS9: an alloca nothing has written yet is live' src/compiler/ir/opt/stack_share.iyi \
  '            row[w] = row[w] | (live[w] & seen[w])' \
  '            row[w] = row[w] | live[w]' \
  -- mutation_check SS9 stack-share paths || fail 'SS9 was not caught'
mutation_result SS9
prove_mutation 'SS10: what an earlier block wrote is not known past the next block' src/compiler/ir/opt/stack_share.iyi \
  '            now = begun[s][w] | begun[b][w] | touched[b][w]' \
  '            now = begun[s][w] | touched[b][w]' \
  -- mutation_check SS10 stack-share loop_carried_keep || fail 'SS10 was not caught'
mutation_result SS10
prove_mutation 'IL1: a call in a loop takes the loop limit anywhere' src/compiler/ir/opt/inline.iyi \
  '(cost <= 120 && (loops.include?(block, home) || only_calls?(fn)))' \
  '(cost <= 120)' \
  -- mutation_check IL1 inline straight_site_midsize_keep || fail 'IL1 was not caught'
mutation_result IL1
prove_mutation 'IL2: the loop limit is the limit of every callee' src/compiler/ir/opt/inline.iyi \
  '(cost <= 120 && (loops.include?(block, home) || only_calls?(fn)))' \
  '(loops.include?(block, home))' \
  -- mutation_check IL2 inline loop_site_large_keep || fail 'IL2 was not caught'
mutation_result IL2
prove_mutation 'IB1: a function whose every call has its copy still takes room' src/compiler/ir/opt/inline.iyi \
  '    @gone = @gone + instruction_count(callee) if last # budget-gone' \
  '    nil # budget-gone' \
  -- mutation_check IB1 inline budget_gone || fail 'IB1 was not caught'
mutation_result IB1
prove_mutation 'IB2: a callee that costs less than its call waits for room' src/compiler/ir/opt/inline.iyi \
  '  return true if cost < 10 && growth <= 24 # inline-as-the-call' \
  '  nil # inline-as-the-call' \
  -- mutation_check IB2 inline budget_gone || fail 'IB2 was not caught'
mutation_result IB2
prove_mutation 'IB4: a long raise is copied with the few instructions ahead of it' src/compiler/ir/opt/inline.iyi \
  '  return true if cost < 10 && growth <= 24 # inline-as-the-call' \
  '  return true if cost < 10 # inline-as-the-call' \
  -- mutation_check IB4 inline long_raise || fail 'IB4 was not caught'
mutation_result IB4
prove_mutation 'IB3: a step of an address costs what a sum does' src/compiler/ir/opt/inline.iyi \
  'elsif inst.op == Op::Gep || inst.op == Op::SExt || inst.op == Op::ZExt || inst.op == Op::Trunc || inst.op == Op::ExtractValue' \
  'elsif inst.op == Op::ExtractValue' \
  -- mutation_check IB3 inline free_steps || fail 'IB3 was not caught'
mutation_result IB3
prove_mutation 'IL3: the copies of larger callees have the whole budget' src/compiler/ir/opt/inline.iyi \
  '    return false if budget.large_used + growth > budget.limit // 6' \
  '    return false if budget.large_used + growth > budget.limit' \
  -- mutation_check IL3 inline loop_site_large || fail 'IL3 was not caught'
mutation_result IL3
prove_mutation 'IL4: a function of any size that makes one call takes a large callee' src/compiler/ir/opt/inline.iyi \
  'fn.blocks[0].insts.size <= 12 # wrapper-size' \
  'fn.blocks[0].insts.size <= 120 # wrapper-size' \
  -- mutation_check IL4 inline wrapper || fail 'IL4 was not caught'
mutation_result IL4
prove_mutation 'IL5: a function that makes two calls takes both callees' src/compiler/ir/opt/inline.iyi \
  '  fn.blocks[0].insts.count { |inst| inst.op == Op::Call } == 1' \
  '  fn.blocks[0].insts.count { |inst| inst.op == Op::Call } >= 1' \
  -- mutation_check IL5 inline wrapper || fail 'IL5 was not caught'
mutation_result IL5
prove_mutation 'IL6: a function that makes one call keeps it when the callee leads back' src/compiler/ir/opt/inline.iyi \
  '  if graph.same_component?(fn, callee) && !only_calls?(fn)' \
  '  if graph.same_component?(fn, callee)' \
  -- mutation_check IL6 inline wrapper || fail 'IL6 was not caught'
mutation_result IL6
prove_mutation "IL7: a comparison or a field read is held to the caller's size" src/compiler/ir/opt/inline.iyi \
  '  return true if trivial?(callee) # trivial-callee' \
  '  return true if trivial?(callee) && instruction_count(fn) < 3000 # trivial-callee' \
  -- generated_mutation_check IL7 inline full_caller || fail 'IL7 was not caught'
mutation_result IL7
prove_mutation 'CSE-class: an element of an array is read as any memory' src/compiler/ir/opt/cse.iyi \
  '    return 2 # mutation CSE-class: an element is read as any memory' \
  '    return 0 # mutation CSE-class: an element is read as any memory' \
  -- mutation_check CSE-class cse array_classes || fail 'CSE-class was not caught'
mutation_result CSE-class
prove_mutation 'CSE-leaves: a store of a field leaves the fields as they were' src/compiler/ir/opt/cse.iyi \
  '    store_class(inst) == (channel == 1 ? 2 : 1)' \
  '    store_class(inst) == (channel == 1 ? 1 : 2)' \
  -- mutation_check CSE-leaves cse array_classes || fail 'CSE-leaves was not caught'
mutation_result CSE-leaves
prove_mutation 'CSE-increment: an incremented array field is taken from the load before the element store' src/compiler/ir/opt/cse.iyi \
  '            if counts_in_place?(inst) # mutation CSE-increment: an incremented field is read again' \
  '            if false # mutation CSE-increment: an incremented field is read again' \
  -- mutation_check CSE-increment cse array_increment || fail 'CSE-increment was not caught'
mutation_result CSE-increment
prove_mutation 'LH1: a load of an array field leaves a loop whose header never touches the array' src/compiler/ir/opt/licm.iyi \
  '      break unless (@writes[loop_id] & blocked) == 0 && (entry_way(loop_id).includes?(at) || (field && entry_touches?(loop_id, inst.args[0].as(Inst))) || object_load?(inst, at, loop_id)) # licm-load-guard' \
  '      break unless (@writes[loop_id] & blocked) == 0 # licm-load-guard' \
  -- mutation_check LH1 licm array_field_stays || fail 'LH1 was not caught'
mutation_result LH1
prove_mutation 'LH2: a call in the loop does not stop a field load leaving it' src/compiler/ir/opt/licm.iyi \
  '    blocked = cls == 1 ? 3 : (cls == 2 ? 5 : 7) # a load of a class is changed by a write to it or to anything' \
  '    blocked = cls == 1 ? 2 : (cls == 2 ? 4 : 6) # a load of a class is changed by a write to it or to anything' \
  -- mutation_check LH2 licm array_field_stays || fail 'LH2 was not caught'
mutation_result LH2
prove_mutation 'LH3: a store of an array field does not stop a field load leaving the loop' src/compiler/ir/opt/licm.iyi \
  '    return 2 if cls == 1' \
  '    return 4 if cls == 1' \
  -- mutation_check LH3 licm array_field_stays || fail 'LH3 was not caught'
mutation_result LH3
prove_mutation 'LH4: the first turn of any counted loop runs its body' src/compiler/ir/opt/licm.iyi \
  '    target = @cfg.index(holds.as(Bool) ? term.targets[0] : term.targets[1]) # licm-first-turn' \
  '    target = @cfg.index(term.targets[0]) # licm-first-turn' \
  -- mutation_check LH4 licm array_field_first_turn || fail 'LH4 was not caught'
mutation_result LH4
prove_mutation 'LC1: a check leaves a loop past a call or a store' src/compiler/ir/opt/licm.iyi \
  '    while way.size < 6 && @cfg.block(b).insts.none? { |inst| inst.op == Op::Call || inst.op == Op::Invoke || writes_memory?(inst) || opaque?(inst) } # entry-way-quiet' \
  '    while way.size < 6 # entry-way-quiet' \
  -- mutation_check LC1 licm check_stays || fail 'LC1 was not caught'
mutation_result LC1
prove_mutation 'LC2: a check of the turn leaves the loop' src/compiler/ir/opt/licm.iyi \
  '    return false unless outside_value?(check.args[0], entry) # check-invariant' \
  '    nil # check-invariant' \
  -- mutation_check LC2 licm check_stays || fail 'LC2 was not caught'
mutation_result LC2
prove_mutation 'LC3: a check that names the turn in what it raises leaves the loop' src/compiler/ir/opt/licm.iyi \
  '!(arg.is_a?(Inst) && own.has_key?(arg.as(Inst))) && !outside_value?(arg, entry) } # check-raises-alone' \
  'false } # check-raises-alone' \
  -- mutation_check LC3 licm check_stays || fail 'LC3 was not caught'
mutation_result LC3
prove_mutation 'LC4: a check leaves a loop that may not turn' src/compiler/ir/opt/licm.iyi \
  '      following = @cfg.block(b).terminator.op == Op::Br ? @cfg.succs(b)[0] : (way.size == 1 ? first_turn(loop_id) : -1)' \
  '      following = @cfg.block(b).terminator.op == Op::Br ? @cfg.succs(b)[0] : (way.size == 1 ? @cfg.succs(b)[0] : -1)' \
  -- mutation_check LC4 licm check_stays || fail 'LC4 was not caught'
mutation_result LC4
prove_mutation 'LC5: the two ways of a check are exchanged' src/compiler/ir/opt/licm.iyi \
  'raises == 0 ? [raising, after] : [after, raising]) # check-ways' \
  'raises == 0 ? [after, raising] : [raising, after]) # check-ways' \
  -- mutation_check LC5 licm check_first_turn || fail 'LC5 was not caught'
mutation_result LC5
prove_mutation 'LC6: a load of a global leaves the loop' src/compiler/ir/opt/licm.iyi \
  '    return -1 unless inst.args[0].is_a?(Inst) # licm-global-stays' \
  '    nil # licm-global-stays' \
  -- mutation_check LC6 licm first_turn_load_stays || fail 'LC6 was not caught'
mutation_result LC6
prove_mutation 'PX1: a zero extension keeps the signed order' src/compiler/ir/opt/prove.iyi \
  'right.is_a?(Inst) && right.as(Inst).op == Op::SExt # prove-extended-pair' \
  'right.is_a?(Inst) && (right.as(Inst).op == Op::SExt || right.as(Inst).op == Op::ZExt) # prove-extended-pair' \
  -- mutation_check PX1 prove extended_pair_keep || fail 'PX1 was not caught'
mutation_result PX1
prove_mutation 'PX2: a number past a narrow type is taken for one of it' src/compiler/ir/opt/prove.iyi \
  'int_value(a).nil? && number >= min_int(bits) && number <= max_int(bits) # prove-extended-number' \
  'int_value(a).nil? # prove-extended-number' \
  -- mutation_check PX2 prove extended_number_keep || fail 'PX2 was not caught'
mutation_result PX2
prove_mutation 'PS1: a shift up that leaves the type has a range' src/compiler/ir/opt/prove.iyi \
  '      return nil unless positive && source.hi <= hi >> places # prove-shl-fits' \
  '      return nil unless positive # prove-shl-fits' \
  -- mutation_check PS1 prove shifted_keep || fail 'PS1 was not caught'
mutation_result PS1
prove_mutation 'LY1: the way of an index below its size goes behind' src/compiler/ir/opt/layout.iyi \
  '    other = @cfg.index(term.targets[1])' \
  '    other = @cfg.index(term.targets[0])' \
  -- mutation_check LY1 layout index_slow_way || fail 'LY1 was not caught'
mutation_result LY1
prove_mutation 'MR1: a part of a slot is taken for its bits' src/compiler/ir/opt/mem2reg.iyi \
  '  (a.int? && b.float? || a.float? && b.int?) && a.bits == b.bits # mem2reg-same-bits' \
  '  (a.int? && b.float? || a.float? && b.int?) # mem2reg-same-bits' \
  -- mutation_check MR1 sroa punned_keep || fail 'MR1 was not caught'
mutation_result MR1
prove_mutation 'LP1: the proof runs once' src/compiler/ir/opt/pipeline.iyi \
  'PassId::Licm, PassId::Cse, PassId::Prove,' \
  'PassId::Licm, PassId::Cse,' \
  -- mutation_check LP1 release late_prove || fail 'LP1 was not caught'
mutation_result LP1
prove_mutation 'FR1: a constant on the left keeps the predicate of a constant on the right' src/compiler/ir/opt/fold.iyi \
  '  if swapped
    predicate = if' \
  '  if false
    predicate = if' \
  -- mutation_check FR1 simplify fold_icmp_range_open || fail 'FR1 was not caught'
mutation_result FR1
prove_mutation 'FR2: x > the second largest is never true' src/compiler/ir/opt/fold.iyi \
  '           elsif predicate == IntPredicate::UGT.value.to_i64 && cu == largest' \
  '           elsif predicate == IntPredicate::UGT.value.to_i64 && cu >= largest &- 1_u64' \
  -- mutation_check FR2 simplify fold_icmp_range_open || fail 'FR2 was not caught'
mutation_result FR2
prove_mutation 'FR3: x > the signed largest minus one is never true' src/compiler/ir/opt/fold.iyi \
  '           elsif predicate == IntPredicate::SGT.value.to_i64 && cu == half - 1_u64' \
  '           elsif predicate == IntPredicate::SGT.value.to_i64 && cu == half' \
  -- mutation_check FR3 simplify fold_icmp_range || fail 'FR3 was not caught'
mutation_result FR3
prove_mutation 'R5a: the induction lower bound is the least start' src/compiler/ir/opt/prove.iyi \
  'return Interval.new(start_lo, upper)' \
  'return Interval.new(start_hi, upper)' \
  -- mutation_check R5a prove induction_start_negative || fail 'R5a was not caught'
mutation_result R5a
prove_mutation 'R5b: an exact sum that wraps is not a range' src/compiler/ir/opt/prove.iyi \
  '      return exact if exact.lo >= lo && exact.hi <= hi # mutation R5-wrap: the exact result must fit the type' \
  '      return exact if exact.lo >= lo # mutation R5-wrap: the exact result must fit the type' \
  -- mutation_check R5b prove wrap_add_keep || fail 'R5b was not caught'
mutation_result R5b
prove_mutation 'R5c: a product whose ends are swapped is an empty range' src/compiler/ir/opt/prove.iyi \
  'return Interval.new(p < q ? p : q, p < q ? q : p)' \
  'return Interval.new(p, q)' \
  -- mutation_check R5c prove range_arith || fail 'R5c was not caught'
mutation_result R5c
prove_mutation 'R5d: a checked result is a range on every use' src/compiler/ir/opt/prove.iyi \
  'return nil unless uses_dominated_by?(leaf, succ)' \
  'return nil unless true' \
  -- mutation_check R5d prove leaf_unchecked_keep || fail 'R5d was not caught'
mutation_result R5d
prove_mutation 'R5e: a dividend of -1 may be unsigned' src/compiler/ir/opt/prove.iyi \
  'return false if x.lo < 0_i64 # mutation R5-div: a dividend that can be negative stays signed' \
  'return false if x.lo < -1_i64 # mutation R5-div: a dividend that can be negative stays signed' \
  -- mutation_check R5e prove srem_keep || fail 'R5e was not caught'
mutation_result R5e
prove_mutation 'R5f: a divisor of -1 may be unsigned' src/compiler/ir/opt/prove.iyi \
  'return false if d.lo <= 0_i64 # mutation R5-divisor: a divisor that can be zero or negative stays signed' \
  'return false if d.lo < -2_i64 # mutation R5-divisor: a divisor that can be zero or negative stays signed' \
  -- mutation_check R5f prove sdiv_divisor_keep || fail 'R5f was not caught'
mutation_result R5f
prove_mutation 'R5g: an unsafe pair gets nsw without its proof' src/compiler/ir/opt/prove.iyi \
  'elsif inst.op == Op::Intrinsic && inst.aux.is_a?(IntrinsicAux) && pair_safe?(inst) # mutation R5-nsw: only a pair safe at its own block gets nsw' \
  'elsif inst.op == Op::Intrinsic && inst.aux.is_a?(IntrinsicAux) && inst.args.size == 2 # mutation R5-nsw: only a pair safe at its own block gets nsw' \
  -- mutation_check R5g prove nsw_keep || fail 'R5g was not caught'
mutation_result R5g
prove_mutation 'R5h: a repeated branch takes the opposite edge fact' src/compiler/ir/opt/prove.iyi \
  'record_known(term.args[0], truth, 0)' \
  'record_known(term.args[0], !truth, 0)' \
  -- mutation_check R5h prove repeat_flag || fail 'R5h was not caught'
mutation_result R5h
prove_mutation 'BR1: an unsigned difference that may go below zero keeps no check' src/compiler/ir/opt/prove.iyi \
  'return y.lo >= 0_i64 && x.lo >= y.hi # prove-usub-below' \
  'return y.lo >= 0_i64 && x.lo >= y.lo # prove-usub-below' \
  -- mutation_check BR1 prove byte_run_keep || fail 'BR1 was not caught'
mutation_result BR1
prove_mutation 'BR2: every test of a difference says it is inside the run' src/compiler/ir/opt/prove.iyi \
  'return unless pred == IntPredicate::ULT.value.to_i64 || pred == IntPredicate::ULE.value.to_i64' \
  'return if false' \
  -- mutation_check BR2 prove byte_run_keep || fail 'BR2 was not caught'
mutation_result BR2
prove_mutation 'CF1: a place in a constant is taken for its first part' src/compiler/ir/opt/simplify.iyi \
  'if left >= at && left < at + @mod.layout.alloc_size(fields[k]) # simplify-field-holds' \
  'if left >= at # simplify-field-holds' \
  -- mutation_check CF1 simplify constant_field || fail 'CF1 was not caught'
mutation_result CF1
prove_mutation 'IFCONV: the bypass takes the step too' src/compiler/ir/opt/ifconv.iyi \
  '  calc.args[1] = step # mutation ifconv-unconditional: the step is the condition' \
  '  nil # mutation ifconv-unconditional: the step is the condition' \
  -- mutation_check IFCONV ifconv checked || fail 'IFCONV was not caught'
mutation_result IFCONV
prove_mutation 'IC1: the bypass edge may bring another value' src/compiler/ir/opt/ifconv.iyi \
  ' && phi.targets[bypass_index] == bypass && phi.args[bypass_index] == x' \
  ' && phi.targets[bypass_index] == bypass' \
  -- mutation_check IC1 ifconv shape || fail 'IC1 was not caught'
mutation_result IC1
prove_mutation 'IC2: the block after the check may do work' src/compiler/ir/opt/ifconv.iyi \
  '  return false unless normal.insts.size == 1 && normal.terminator.op == Op::Br' \
  '  return false unless normal.terminator.op == Op::Br' \
  -- mutation_check IC2 ifconv shape || fail 'IC2 was not caught'
mutation_result IC2
prove_mutation 'IC3: the join may have a second phi' src/compiler/ir/opt/ifconv.iyi \
  '  return false if join.insts.size > 1 && join.insts[1].op == Op::Phi' \
  '  return false if false' \
  -- mutation_check IC3 ifconv shape || fail 'IC3 was not caught'
mutation_result IC3
prove_mutation 'IC4: the failure block may have a phi' src/compiler/ir/opt/ifconv.iyi \
  '  return false unless failure.insts.empty? || failure.insts[0].op != Op::Phi' \
  '  return false if false' \
  -- mutation_check IC4 ifconv shape || fail 'IC4 was not caught'
mutation_result IC4
prove_mutation 'IC5: a step on the false edge is made on the true one' src/compiler/ir/opt/ifconv.iyi \
  '  unless taken_on_true
    step = new_inst(Op::Xor' \
  '  if false
    step = new_inst(Op::Xor' \
  -- mutation_check IC5 ifconv checked || fail 'IC5 was not caught'
mutation_result IC5
prove_mutation 'CH1: a choice takes the constants the wrong way round' src/compiler/ir/opt/ifconv.iyi \
  '  phi.targets[0] == (arm == join ? head : arm) ? 0 : 1' \
  '  phi.targets[0] == (arm == join ? head : arm) ? 1 : 0' \
  -- mutation_check CH1 ifconv choice || fail 'CH1 was not caught'
mutation_result CH1
prove_mutation 'CH2: the complement of a flag is the flag' src/compiler/ir/opt/ifconv.iyi \
  '    return flag_at(head, complement(head, cond), type, shift)' \
  '    return flag_at(head, cond, type, shift)' \
  -- mutation_check CH2 ifconv choice || fail 'CH2 was not caught'
mutation_result CH2
prove_mutation 'CH3: a choice with a third way in is made on two' src/compiler/ir/opt/ifconv.iyi \
  '  return nil unless phi.op == Op::Phi && phi.args.size == 2 && phi.type.int?' \
  '  return nil unless phi.op == Op::Phi && phi.type.int?' \
  -- mutation_check CH3 ifconv choice_keep || fail 'CH3 was not caught'
mutation_result CH3
prove_mutation 'CH4: one of two chosen values is lost' src/compiler/ir/opt/ifconv.iyi \
  '  return nil if join.insts.size > 1 && join.insts[1].op == Op::Phi # choice-one-phi' \
  '  nil # choice-one-phi' \
  -- mutation_check CH4 ifconv choice_keep || fail 'CH4 was not caught'
mutation_result CH4
prove_mutation 'CH5: an expected way is made a select' src/compiler/ir/opt/ifconv.iyi \
  '  if cond.is_a?(Inst) # choice-expected' \
  '  if false && cond.is_a?(Inst) # choice-expected' \
  -- mutation_check CH5 ifconv choice_keep || fail 'CH5 was not caught'
mutation_result CH5
prove_mutation 'CH6: an arm that does something is dropped' src/compiler/ir/opt/ifconv.iyi \
  '  arm.insts.size == 1 && arm.terminator.op == Op::Br && arm.terminator.loop_mark == 0' \
  '  arm.terminator.op == Op::Br && arm.terminator.loop_mark == 0' \
  -- mutation_check CH6 ifconv choice_keep || fail 'CH6 was not caught'
mutation_result CH6
prove_mutation 'CH7: a known truth value is taken on the other side' src/compiler/ir/opt/ifconv.iyi \
  '  if constant != known # flag-side' \
  '  if constant == known # flag-side' \
  -- mutation_check CH7 ifconv choice || fail 'CH7 was not caught'
mutation_result CH7
prove_mutation 'CH11: a complement is the compare itself' src/compiler/ir/opt/ifconv.iyi \
  'other = inverse(test.aux_int)' \
  'other = test.aux_int' \
  -- mutation_check CH11 ifconv choice || fail 'CH11 was not caught'
mutation_result CH11
prove_mutation "CH12: a thread-local's address is asked again" src/compiler/ir/opt/ifconv.iyi \
  'if other >= 0_i64 && !test.args.any? { |arg| thread_local_operand?(arg) }' \
  'if other >= 0_i64' \
  -- mutation_check CH12 ifconv choice || fail 'CH12 was not caught'
mutation_result CH12
prove_mutation 'CH8: a choice made of a later one keeps what is gone' src/compiler/ir/opt/ifconv.iyi \
  '      head.insts.each_with_index { |inst, k| inst.args.each_index { |n| du.add(inst, n) } if k >= made } # choice-of-choice' \
  '      nil # choice-of-choice' \
  -- mutation_check CH8 ifconv choice || fail 'CH8 was not caught'
mutation_result CH8
prove_mutation 'CH10: a known false is a known true' src/compiler/ir/opt/ifconv.iyi \
  'new_inst(known ? Op::Or : Op::And,' \
  'new_inst(known ? Op::And : Op::Or,' \
  -- mutation_check CH10 ifconv choice || fail 'CH10 was not caught'
mutation_result CH10
prove_mutation 'CH9: a truth value of any making is taken' src/compiler/ir/opt/ifconv.iyi \
  'known == 1 && phi.args.any? { |arg| flag?(arg) })' \
  'known == 1)' \
  -- mutation_check CH9 ifconv choice_keep || fail 'CH9 was not caught'
mutation_result CH9
prove_mutation 'M16: trapping division stays in the loop' src/compiler/ir/opt/licm.iyi \
  '  return false if inst.op == Op::SDiv || inst.op == Op::UDiv || inst.op == Op::SRem || inst.op == Op::URem # mutation M16: never speculate integer division' \
  '  return false if inst.op == Op::UDiv || inst.op == Op::SRem || inst.op == Op::URem # mutation M16: never speculate integer division' \
  -- mutation_check M16 licm div_keep || fail 'M16 was not caught'
mutation_result M16
prove_mutation 'M17: hoisted operands dominate the preheader' src/compiler/ir/opt/licm.iyi \
  '    return false unless @dom.dominates?(location, preheader) # mutation M17: the operand must dominate the preheader' \
  '    return false if false # mutation M17: the operand must dominate the preheader' \
  -- mutation_check M17 licm dominance_keep || fail 'M17 was not caught'
mutation_result M17
prove_mutation 'M18: expect false chooses its unlikely successor' src/compiler/ir/opt/layout.iyi \
  '    return @cfg.index(term.targets[0]) if expected.aux_int == 0_i64 # mutation M18: cold false edge' \
  '    return @cfg.index(term.targets[1]) if expected.aux_int == 0_i64 # mutation M18: cold false edge' \
  -- mutation_check M18 layout cold_last || fail 'M18 was not caught'
mutation_result M18
prove_mutation 'M20: preserve every block during layout' src/compiler/ir/opt/layout.iyi \
  '    refill(@fn.blocks, ordered) # mutation M20: preserve every block' \
  '    refill(@fn.blocks, ordered[0, ordered.size - 1]) # mutation M20: preserve every block' \
  -- mutation_check M20 layout unreachable_phi || fail 'M20 was not caught'
mutation_result M20
prove_mutation 'R7a: a loop test stays first in its region' src/compiler/ir/opt/layout.iyi \
  '      orders << rotated_order(post.reversed, region - 1, early) # mutation R7-rotate: the header stays first' \
  '      orders << post.reversed # mutation R7-rotate: the header stays first' \
  -- mutation_check R7a layout rotate_while || fail 'R7a was not caught'
mutation_result R7a
prove_mutation 'R7b: a loop with two inside successors is not rotated' src/compiler/ir/opt/layout.iyi \
  '    inside == 1' \
  '    inside >= 1 # mutation R7-inside: a header with two inside successors is rotated' \
  -- mutation_check R7b layout two_inside_cold || fail 'R7b was not caught'
mutation_result R7b
prove_mutation 'R7c: an unconditional header is not rotated' src/compiler/ir/opt/layout.iyi \
  '    return false unless term.op == Op::CondBr && term.targets[0] != term.targets[1]' \
  '    return false unless (term.op == Op::CondBr && term.targets[0] != term.targets[1]) || term.op == Op::Br # mutation R7-condbr: an unconditional header is rotated' \
  -- mutation_check R7c layout uncond_header_cold || fail 'R7c was not caught'
mutation_result R7c
prove_mutation 'R7d: a search that returns from its body is rotated' src/compiler/ir/opt/layout.iyi \
  ' || early[loop_id] || ' \
  ' || ' \
  -- mutation_check R7d layout early_exit || fail 'R7d was not caught'
mutation_result R7d
prove_mutation 'R7e: an exit through two loops is forgotten by the outer one' src/compiler/ir/opt/layout.iyi \
  '        body[outer] = least if least < body[outer]' \
  '        body[outer] = body[outer]' \
  -- mutation_check R7e layout early_exit || fail 'R7e was not caught'
mutation_result R7e
prove_mutation 'R7f: the exit of a loop test counts as an early one' src/compiler/ir/opt/layout.iyi \
  'if b != @headers[loop_id] && reached < body[loop_id]' \
  'if reached < body[loop_id]' \
  -- mutation_check R7f layout rotate_while || fail 'R7f was not caught'
mutation_result R7f
prove_mutation 'S6P1: forward five-arm dispatch limit' src/compiler/ir/opt/inline.iyi \
  '    return true if suffix > 4 # mutation S6P1: a five-arm chain exceeds the limit' \
  '    return true if suffix > 5 # mutation S6P1: a five-arm chain exceeds the limit' \
  -- generated_mutation_check S6P1 inline dispatch5 || fail 'S6P1 was not caught'
mutation_result S6P1
prove_mutation 'S6P2: invalidate callee after cleanup' src/compiler/ir/opt/pipeline.iyi \
  '            inline_budget.invalidate(fn) # mutation S6P2: invalidate after function cleanup' \
  '            nil # mutation S6P2: invalidate after function cleanup' \
  -- generated_mutation_check S6P2 release cache_cleanup || fail 'S6P2 was not caught'
mutation_result S6P2
prove_mutation 'S6P3: count earlier dispatch starts' src/compiler/ir/opt/inline.iyi \
  '        return true if length + 1 > 4 # mutation S6P3: earlier chain starts also count' \
  '        return true if length + 1 > 5 # mutation S6P3: earlier chain starts also count' \
  -- generated_mutation_check S6P3 inline dispatch5 || fail 'S6P3 was not caught'
mutation_result S6P3
prove_mutation 'R1S: a function is charged its net size change' src/compiler/ir/opt/pipeline.iyi \
  '            inline_budget.settle(start_used, start_size, fn)' \
  '            nil' \
  -- mutation_check R1S release budget_cold_init inline || fail 'R1S was not caught'
mutation_result R1S
prove_mutation 'R1A: no inlining between members of one group' src/compiler/ir/opt/inline.iyi \
  '    return false unless only_site && loops.straight && budget.callee_cost(callee) <= 400 # only-caller-round' \
  '    return false unless loops.straight && budget.callee_cost(callee) <= 400 # only-caller-round' \
  -- mutation_check R1A inline only_caller || fail 'R1A was not caught'
mutation_result R1A
prove_mutation 'R1O: the only caller of a function that leads back to it calls it' src/compiler/ir/opt/inline.iyi \
  '    return false unless only_site && loops.straight && budget.callee_cost(callee) <= 400 # only-caller-round' \
  '    return false # only-caller-round' \
  -- mutation_check R1O inline only_caller || fail 'R1O was not caught'
mutation_result R1O
prove_mutation 'R1P: a call made on some runs alone takes its callee' src/compiler/ir/opt/inline.iyi \
  '    return false unless only_site && loops.straight && budget.callee_cost(callee) <= 400 # only-caller-round' \
  '    return false unless only_site && budget.callee_cost(callee) <= 400 # only-caller-round' \
  -- mutation_check R1P inline only_caller || fail 'R1P was not caught'
mutation_result R1P
prove_mutation 'R1L: an only caller takes in no more than a callee of a loop may hold' src/compiler/ir/opt/inline.iyi \
  '    return false unless only_site && loops.straight && budget.callee_cost(callee) <= 400 # only-caller-round' \
  '    return false unless only_site && loops.straight && budget.callee_cost(callee) <= 120 # only-caller-round' \
  -- mutation_check R1L inline only_caller_large || fail 'R1L was not caught'
mutation_result R1L
# Both places that know the usual size: a call that hands no struct is let through by the second where the first refuses it.
prove_mutation_all 'MC1: a callee a quarter over the old size stays a call' src/compiler/ir/opt/inline.iyi \
  'cost <= 52' \
  'cost <= 40' \
  -- mutation_check MC1 inline mid_callee || fail 'MC1 was not caught'
mutation_result MC1
prove_mutation 'R1C: a raise-path call adds no call-graph edge' src/compiler/ir/opt/callgraph.iyi \
  '              @edges[k] << to unless is_cold' \
  '              @edges[k] << to # mutation R1C: raise-path calls form groups' \
  -- mutation_check R1C inline cold_edge_scc || fail 'R1C was not caught'
mutation_result R1C
prove_mutation 'R1K: no inlining into a raise path' src/compiler/ir/opt/inline.iyi \
  '      next if !moved && cold[home] && !source_mandated?(callee, site)' \
  '      next if false # mutation R1K: raise paths take inlined copies' \
  -- mutation_check R1K inline cold_site || fail 'R1K was not caught'
mutation_result R1K
prove_mutation 'R1R: a recursive callee is copied in round 0 only' src/compiler/ir/opt/inline.iyi \
  '  return false if budget.round > 0 && graph.recursive?(callee)' \
  '  return false if false # mutation R1R: recursive callees are copied in round 1 too' \
  -- mutation_check R1R inline recursive_outside || fail 'R1R was not caught'
mutation_result R1R
prove_mutation 'BC1: the store of a one-word barrier moves into the call' src/compiler/ir/opt/barrier.iyi \
  '            insts << block.insts[k] unless block.insts[k] == store # mutation BC1: the store moves into the call' \
  '            insts << block.insts[k] # mutation BC1: the store moves into the call' \
  -- mutation_check BC1 barrier-call one_slot || fail 'BC1 was not caught'
mutation_result BC1
prove_mutation 'BC2: only a one-word shade becomes the call' src/compiler/ir/opt/barrier.iyi \
  '    return false unless direct_call?(shade, @shade_fn, 2) && int_value(shade.args[2]) == 1_i64 # mutation BC2: one word' \
  '    return false unless direct_call?(shade, @shade_fn, 2) # mutation BC2: one word' \
  -- mutation_check BC2 barrier-call two_words_keep || fail 'BC2 was not caught'
mutation_result BC2
prove_mutation 'BC3: the shaded slot is the one stored to' src/compiler/ir/opt/barrier.iyi \
  '    !slot.nil? && !shaded.nil? && slot.base == shaded.base && slot.offset == shaded.offset # mutation BC3: at the slot stored to' \
  '    !slot.nil? && !shaded.nil? && slot.base == shaded.base # mutation BC3: at the slot stored to' \
  -- mutation_check BC3 barrier-call two_words_keep || fail 'BC3 was not caught'
mutation_result BC3
prove_mutation 'S9B2: early barrier never removes a heap destination' src/compiler/ir/opt/barrier.iyi \
  '    return stack if stack_only # mutation S9B2: early pass must not remove a heap barrier' \
  '    return true if stack_only # mutation S9B2: early pass must not remove a heap barrier' \
  -- mutation_check S9B2 barrier-stack stack_mode_heap_keep barrier || fail 'S9B2 was not caught'
mutation_result S9B2
prove_mutation 'S9B1: heap pointer stores retain their barriers' src/compiler/ir/opt/barrier.iyi \
  '        return false unless constant_nonpointer?(store.args[0]) # mutation S9B1: only pointer-free stored values' \
  '        return false unless true # mutation S9B1: only pointer-free stored values' \
  -- mutation_check S9B1 barrier heap_keep || fail 'S9B1 was not caught'
mutation_result S9B1
prove_mutation 'S9B3: merged stores preexist the bracket' src/compiler/ir/opt/barrier.iyi \
  '      return false if forbidden.has_key?(store.args[0]) # mutation S9B3: values must be live at a stop before the bracket' \
  '      return false if false # mutation S9B3: values must be live at a stop before the bracket' \
  -- mutation_check S9B3 barrier merge_value_between_keep || fail 'S9B3 was not caught'
mutation_result S9B3
prove_mutation 'S9B4: partition publication keeps barriers' src/compiler/ir/opt/barrier.iyi \
  '  return false if partitioned # mutation S9B4: partition publication needs the untouched barrier' \
  '  return false if false # mutation S9B4: partition publication needs the untouched barrier' \
  -- mutation_check S9B4 barrier partition_publish_call_keep || fail 'S9B4 was not caught'
mutation_result S9B4
prove_mutation 'S9B5: merged barriers shade the full range' src/compiler/ir/opt/barrier.iyi \
  'union_words = (upper - lower) // 8_i64 # mutation S9B5: shade the union' \
  'union_words = 1_i64 # mutation S9B5: shade the union' \
  -- mutation_check S9B5 barrier merge_fields || fail 'S9B5 was not caught'
mutation_result S9B5
prove_mutation 'S9E1: stored object pointers escape' src/compiler/ir/opt/escape.iyi \
  '            safe = false # mutation S9-store: change false to true' \
  '            safe = true # mutation S9-store: change false to true' \
  -- mutation_check S9E1 escape stored_global || fail 'S9E1 was not caught'
mutation_result S9E1
prove_mutation 'S9E2: ordinary call arguments escape' src/compiler/ir/opt/escape.iyi \
  '            safe = barrier_use?(inst, index) && bounded_barrier?(inst, candidate, offsets) && argument_attributes_safe?(inst, index, candidate, offsets) # mutation S9-call: change to true' \
  '            safe = true # mutation S9-call: change to true' \
  -- mutation_check S9E2 escape passed_call || fail 'S9E2 was not caught'
mutation_result S9E2
prove_mutation 'S9E3: loop-carried objects escape' src/compiler/ir/opt/escape.iyi \
  '              safe = false if cyclic_phi[inst] # mutation S9-loop: change false to true' \
  '              safe = true if cyclic_phi[inst] # mutation S9-loop: change false to true' \
  -- mutation_check S9E3 escape loop_carried || fail 'S9E3 was not caught'
mutation_result S9E3
prove_mutation 'S9E4: program-lifetime frames are excluded' src/compiler/ir/opt/escape.iyi \
  '  return false if fn.declaration? || frames.protects?(fn) # mutation S9-top-call: remove top-level exclusion' \
  '  return false if fn.declaration? # mutation S9-top-call: remove top-level exclusion' \
  -- mutation_check S9E4 escape entry_chain || fail 'S9E4 was not caught'
mutation_result S9E4
prove_mutation 'S9E5: each loop iteration clears its object' src/compiler/ir/opt/escape.iyi \
  '    zero_site = site # mutation S9-zero: change site to entry_anchor' \
  '    zero_site = entry_anchor # mutation S9-zero: change site to entry_anchor' \
  -- mutation_check S9E5 escape loop_local || fail 'S9E5 was not caught'
mutation_result S9E5
prove_mutation 'S9E6: headed objects receive a header store' src/compiler/ir/opt/escape.iyi \
  '      add_before(insertions, site, header_store) # mutation S9-header: remove this line' \
  '      nil # mutation S9-header: remove this line' \
  -- mutation_check S9E6 escape headed || fail 'S9E6 was not caught'
mutation_result S9E6
prove_mutation 'S9E7: partition entry uses disable promotion' src/compiler/ir/opt/escape.iyi \
  '    value.name == "__iyi_new_shared" || value.name == "__iyi_publish" # mutation S9-partition: return false here' \
  '    false # mutation S9-partition: return false here' \
  -- mutation_check S9E7 escape partition_shared_call || fail 'S9E7 was not caught'
mutation_result S9E7
prove_mutation 'S9E8: heap pointer slots remain aligned on stack' src/compiler/ir/opt/escape.iyi \
  '          candidate.bad = true unless shape && shape.aligned # mutation S9-layout: ignore unaligned pointer slots' \
  '          candidate.bad = true unless shape # mutation S9-layout: ignore unaligned pointer slots' \
  -- mutation_check S9E8 escape packed_partial_store || fail 'S9E8 was not caught'
mutation_result S9E8
prove_mutation 'S9E9: direct entry frames are excluded' src/compiler/ir/opt/escape.iyi \
  '  fn.name == "__iyi_main" || fn.name == "__crystal_main" || fn.name == "__iyi_program" || fn.name == "__iyi_enter" || fn.name == "main" # mutation S9-top: return false' \
  '  false # mutation S9-top: return false' \
  -- mutation_check S9E9 escape top_level || fail 'S9E9 was not caught'
mutation_result S9E9
prove_mutation 'S9E10: recursive functions are excluded' src/compiler/ir/opt/escape.iyi \
  '  return false if cycles.recursive?(fn)' \
  '  nil' \
  -- mutation_check S9E10 escape recursive || fail 'S9E10 was not caught'
mutation_result S9E10
prove_mutation 'S9E11: typed pointer slots remain aligned' src/compiler/ir/opt/escape.iyi \
  '  aligned_span?(span, 0_i64, 8_i64) # mutation S9-slot: accept an unaligned pointer word' \
  '  true # mutation S9-slot: accept an unaligned pointer word' \
  -- mutation_check S9E11 escape unaligned_pointer_hint || fail 'S9E11 was not caught'
mutation_result S9E11
prove_mutation 'S9E12: indirect calls may recurse' src/compiler/ir/opt/escape.iyi \
  '      edges[k] << hub if callbacks && indirect' \
  '      nil if callbacks && indirect' \
  -- mutation_check S9E12 escape indirect_recursion || fail 'S9E12 was not caught'
mutation_result S9E12
prove_mutation 'S9E13: declarations may call back' src/compiler/ir/opt/escape.iyi \
  '      edges[k] << hub if callbacks && fn.declaration? # mutation S9-declaration: a declaration may call back' \
  '      nil if callbacks && fn.declaration? # mutation S9-declaration: a declaration may call back' \
  -- mutation_check S9E13 escape declaration_callback || fail 'S9E13 was not caught'
mutation_result S9E13
prove_mutation 'S9E-scale-indirect: indirect callers must not expand the callback product' src/compiler/ir/opt/escape.iyi \
  '      edges[k] << hub if callbacks && indirect' \
  '      if callbacks && indirect
        t = 0
        while t < mod.functions.size
          candidate = mod.functions[t]
          if addresses.has_key?(candidate) || (!candidate.declaration? && candidate.linkage != Linkage::Internal && candidate.linkage != Linkage::Private)
            edges[k] << t
          end
          t = t + 1
        end
      end' \
  -- call_graph_mutation_check S9E-scale-indirect || fail 'S9E-scale-indirect was not caught'
mutation_result S9E-scale-indirect
test ! -f "$WORK/S9E-scale-indirect.ratio" || cat "$WORK/S9E-scale-indirect.ratio"
prove_mutation 'S9E-scale-declaration: declarations must not expand the callback product' src/compiler/ir/opt/escape.iyi \
  '      edges[k] << hub if callbacks && fn.declaration? # mutation S9-declaration: a declaration may call back' \
  '      if callbacks && fn.declaration?
        t = 0
        while t < mod.functions.size
          candidate = mod.functions[t]
          if addresses.has_key?(candidate) || (!candidate.declaration? && candidate.linkage != Linkage::Internal && candidate.linkage != Linkage::Private)
            edges[k] << t
          end
          t = t + 1
        end
      end' \
  -- call_graph_mutation_check S9E-scale-declaration || fail 'S9E-scale-declaration was not caught'
mutation_result S9E-scale-declaration
test ! -f "$WORK/S9E-scale-declaration.ratio" || cat "$WORK/S9E-scale-declaration.ratio"
prove_mutation 'S9E14: every function is a callback target' src/compiler/ir/opt/escape.iyi \
  '      edges[hub] << k if callbacks && (addresses.has_key?(fn) ||' \
  '      edges[hub] << k if callbacks && (true ||' \
  -- mutation_check S9E14 escape indirect_nonrecursive || fail 'S9E14 was not caught'
mutation_result S9E14
prove_mutation 'S9E-callback-small: allow a bounded callback-cycle frame' src/compiler/ir/opt/escape.iyi \
  '    next if callback_cycles.recursive?(fn) && frame + bytes > 128_i64 # mutation S9-callback-budget: cap callback cycles' \
  '    next if callback_cycles.recursive?(fn) # mutation S9-callback-budget: cap callback cycles' \
  -- mutation_check S9E-callback-small escape callback_budget || fail 'S9E-callback-small was not caught'
mutation_result S9E-callback-small
prove_mutation 'S9E-callback-cap: reject an oversized callback-cycle frame' src/compiler/ir/opt/escape.iyi \
  '    next if callback_cycles.recursive?(fn) && frame + bytes > 128_i64 # mutation S9-callback-budget: cap callback cycles' \
  '    nil # mutation S9-callback-budget: cap callback cycles' \
  -- mutation_check S9E-callback-cap escape declaration_callback || fail 'S9E-callback-cap was not caught'
mutation_result S9E-callback-cap
prove_mutation 'S9E-callback-sum: bound all slots together' src/compiler/ir/opt/escape.iyi \
  '    next if callback_cycles.recursive?(fn) && frame + bytes > 128_i64 # mutation S9-callback-budget: cap callback cycles' \
  '    next if callback_cycles.recursive?(fn) && bytes > 128_i64 # mutation S9-callback-budget: cap callback cycles' \
  -- mutation_check S9E-callback-sum escape callback_rounds || fail 'S9E-callback-sum was not caught'
mutation_result S9E-callback-sum
prove_mutation 'S9E-callback-nonentry: count non-entry stack slots' src/compiler/ir/opt/escape.iyi \
  '  fn.blocks.each do |block| # mutation S9-callback-nonentry: count every block' \
  '  [fn.blocks[0]].each do |block| # mutation S9-callback-nonentry: count every block' \
  -- mutation_check S9E-callback-nonentry escape callback_nonentry || fail 'S9E-callback-nonentry was not caught'
mutation_result S9E-callback-nonentry
prove_mutation 'S9E-callback-capture: reject a captured callback-cycle object' src/compiler/ir/opt/escape.iyi \
  '            safe = barrier_use?(inst, index) && bounded_barrier?(inst, candidate, offsets) && argument_attributes_safe?(inst, index, candidate, offsets) # mutation S9-call: change to true' \
  '            safe = true # mutation S9-call: change to true' \
  -- mutation_check S9E-callback-capture escape callback_budget || fail 'S9E-callback-capture was not caught'
mutation_result S9E-callback-capture
prove_mutation 'S9E15: persist frame-cap rejection' src/compiler/ir/opt/escape.iyi \
  '      mark_capped(insertions, replacements, candidate.call) # mutation S9-cap-mark: preserve a cap rejection' \
  '      nil # mutation S9-cap-mark: preserve a cap rejection' \
  -- mutation_check S9E15 escape frame_cap || fail 'S9E15 was not caught'
mutation_result S9E15
prove_mutation 'S9E16: do not promote a marked call' src/compiler/ir/opt/escape.iyi \
  '  return nil if frame_capped?(inst) # mutation S9-capped: a marked call stays on the heap' \
  '  nil # mutation S9-capped: a marked call stays on the heap' \
  -- mutation_check S9E16 escape frame_cap_marked || fail 'S9E16 was not caught'
mutation_result S9E16
prove_mutation 'S9E17: preserve the object size cap' src/compiler/ir/opt/escape.iyi \
  '  return nil unless size && flags && size > 0_i64 && size <= 512_i64 && flags >= 0_i64 && flags <= 3_i64 # mutation S9-size-cap: cap individual objects' \
  '  return nil unless size && flags && size > 0_i64 && size <= 1024_i64 && flags >= 0_i64 && flags <= 3_i64 # mutation S9-size-cap: cap individual objects' \
  -- mutation_check S9E17 escape oversize || fail 'S9E17 was not caught'
mutation_result S9E17
prove_mutation 'S9E31: an empty allocation stays on the heap' src/compiler/ir/opt/escape.iyi \
  '  return nil unless size && flags && size > 0_i64 && size <= 512_i64 && flags >= 0_i64 && flags <= 3_i64 # mutation S9-size-cap: cap individual objects' \
  '  return nil unless size && flags && size >= 0_i64 && size <= 512_i64 && flags >= 0_i64 && flags <= 3_i64 # mutation S9-size-cap: cap individual objects' \
  -- mutation_check S9E31 escape unsupported_allocations || fail 'S9E31 was not caught'
mutation_result S9E31
prove_mutation 'S9E32: unknown allocation flags stay on the heap' src/compiler/ir/opt/escape.iyi \
  '  return nil unless size && flags && size > 0_i64 && size <= 512_i64 && flags >= 0_i64 && flags <= 3_i64 # mutation S9-size-cap: cap individual objects' \
  '  return nil unless size && flags && size > 0_i64 && size <= 512_i64 && flags >= 0_i64 && flags <= 7_i64 # mutation S9-size-cap: cap individual objects' \
  -- mutation_check S9E32 escape unsupported_allocations || fail 'S9E32 was not caught'
mutation_result S9E32
prove_mutation 'S9E18: preserve the function frame cap' src/compiler/ir/opt/escape.iyi \
  '    if frame + bytes > 2048_i64' \
  '    if frame + bytes > 4096_i64' \
  -- mutation_check S9E18 escape frame_cap || fail 'S9E18 was not caught'
mutation_result S9E18
prove_mutation 'S9E19: pointerful promotion requires a layout hint' src/compiler/ir/opt/escape.iyi \
  '          candidate.bad = true if (candidate.flags & 2_i64) == 0_i64 # mutation S9-hint: pointerful objects need a layout hint' \
  '          nil # mutation S9-hint: pointerful objects need a layout hint' \
  -- mutation_check S9E19 escape packed_partial_literal || fail 'S9E19 was not caught'
mutation_result S9E19
prove_mutation 'S9E20: alien aliases poison a candidate' src/compiler/ir/opt/escape.iyi \
  '    candidate.bad = true unless alias_instruction?(value) # mutation S9-alias: alien pointers poison the candidate' \
  '    nil # mutation S9-alias: alien pointers poison the candidate' \
  -- mutation_check S9E20 escape mixed_unused_keep || fail 'S9E20 was not caught'
mutation_result S9E20
prove_mutation 'S9E21: address-taken entry excludes all frames' src/compiler/ir/opt/escape.iyi \
  '      @uncertain = true if @addresses.has_key?(fn)' \
  '      nil if @addresses.has_key?(fn)' \
  -- mutation_check S9E21 escape entry_address_taken || fail 'S9E21 was not caught'
mutation_result S9E21
prove_mutation 'S9E22: atomic accesses stay on the heap' src/compiler/ir/opt/escape.iyi \
  '  !mem.volatile && mem.ordering == Ordering::NotAtomic # mutation S9-atomic: only ordinary accesses may promote' \
  '  true # mutation S9-atomic: only ordinary accesses may promote' \
  -- mutation_check S9E22 escape atomic || fail 'S9E22 was not caught'
mutation_result S9E22
prove_mutation 'S9E23: low header bits stay on the heap' src/compiler/ir/opt/escape.iyi \
  '    return false unless inst.op == Op::Load && candidate.headed? && span.low >= -4_i64 && span.high < 0_i64 && info.store <= -span.high # mutation S9-header-low: reject low header bits' \
  '    return false unless inst.op == Op::Load && candidate.headed? && span.low >= -8_i64 && span.high < 0_i64 && info.store <= -span.high # mutation S9-header-low: reject low header bits' \
  -- mutation_check S9E23 escape header_low_bits || fail 'S9E23 was not caught'
mutation_result S9E23
prove_mutation 'S9E24: barrier words stay within object' src/compiler/ir/opt/escape.iyi \
  '  words <= (candidate.size - span.high) // 8_i64 # mutation S9-barrier-bound: shade stays within object' \
  '  true # mutation S9-barrier-bound: shade stays within object' \
  -- mutation_check S9E24 escape barrier_bounds_keep || fail 'S9E24 was not caught'
mutation_result S9E24
prove_mutation 'S9E25: bulk copy source must be stack or same object' src/compiler/ir/opt/escape.iyi \
  '  return false unless origin.is_a?(Inst) && origin.as(Inst).op == Op::Alloca && origin.as(Inst).aux.is_a?(GepAux) # mutation S9-bulk-source: source must be stack or same object' \
  '  return true unless origin.is_a?(Inst) && origin.as(Inst).op == Op::Alloca && origin.as(Inst).aux.is_a?(GepAux) # mutation S9-bulk-source: source must be stack or same object' \
  -- mutation_check S9E25 escape bulk_source_keep || fail 'S9E25 was not caught'
mutation_result S9E25
prove_mutation 'S9E26: bulk copy preserves pointer alignment' src/compiler/ir/opt/escape.iyi \
  '  return false unless aligned_span?(target, 0_i64, 8_i64) && aligned_span?(source_span, 0_i64, 8_i64) # mutation S9-bulk-align: do not shift pointer words' \
  '  nil # mutation S9-bulk-align: do not shift pointer words' \
  -- mutation_check S9E26 escape bulk_align_keep || fail 'S9E26 was not caught'
mutation_result S9E26
prove_mutation 'S9E30: bulk copy length covers whole words' src/compiler/ir/opt/escape.iyi \
  '  return false unless source_span && length % 8_i64 == 0_i64' \
  '  return false unless source_span' \
  -- mutation_check S9E30 escape bulk_partial_word_keep || fail 'S9E30 was not caught'
mutation_result S9E30
prove_mutation 'S9E27: barrier call alignment is honored' src/compiler/ir/opt/escape.iyi \
  '      return false unless aligned_pointer?(candidate, inst.args[index], attr.int_value.to_i64, offsets) # mutation S9-call-offset-align: honor actual pointer offset' \
  '      nil # mutation S9-call-offset-align: honor actual pointer offset' \
  -- mutation_check S9E27 escape barrier_align_keep || fail 'S9E27 was not caught'
mutation_result S9E27
prove_mutation 'S9E28: object pointer compares are permitted' src/compiler/ir/opt/escape.iyi \
  '          elsif harmless_compare?(inst, index, sets) # mutation S9-compare: compare only null or same object' \
  '          elsif false # mutation S9-compare: compare only null or same object' \
  -- mutation_check S9E28 escape pointer_compare || fail 'S9E28 was not caught'
mutation_result S9E28
prove_mutation 'S9E29: zero each loop allocation before a read' src/compiler/ir/opt/escape.iyi \
  '    zero_site = site # mutation S9-zero: change site to entry_anchor' \
  '    zero_site = entry_anchor # mutation S9-zero: change site to entry_anchor' \
  -- mutation_check S9E29 escape loop_read_zero || fail 'S9E29 was not caught'
mutation_result S9E29
for pass in escape barrier barrier-stack; do
  label="S9ASM-$pass"
  prove_mutation "$label: assembly partition use disables $pass" src/compiler/ir/opt/escape.iyi \
    '    template.includes?("__iyi_new_shared") || template.includes?("__iyi_publish")' \
    '    false' \
    -- mutation_check "$label" "$pass" partition_asm_keep release || fail "$label was not caught"
  mutation_result "$label"
done
prove_mutation 'S9B6: canonical narrow GEP index' src/compiler/ir/opt/barrier.iyi \
  '    first = int_value(inst.args[1]) # mutation S9-canonical-gep: sign-extend narrow indices' \
  '    first = inst.args[1].as(Inst).aux_int # mutation S9-canonical-gep: sign-extend narrow indices' \
  -- mutation_check S9B6 barrier merge_narrow_gep_keep || fail 'S9B6 was not caught'
mutation_result S9B6
prove_mutation 'S9B7: canonical nested GEP index' src/compiler/ir/opt/barrier.iyi \
  '      n = int_value(inst.args[index]) # mutation S9-canonical-gep-nested: sign-extend narrow indices' \
  '      n = inst.args[index].as(Inst).aux_int # mutation S9-canonical-gep-nested: sign-extend narrow indices' \
  -- mutation_check S9B7 barrier merge_narrow_nested_keep || fail 'S9B7 was not caught'
mutation_result S9B7
prove_mutation 'S9B8: sign extend i1 GEP index' src/compiler/ir/opt/barrier.iyi \
  '    first = -1_i64 if inst.args[1].type.bits == 1 && first == 1_i64 # mutation S9-gep-i1-first: sign-extend i1' \
  '    nil if inst.args[1].type.bits == 1 && first == 1_i64 # mutation S9-gep-i1-first: sign-extend i1' \
  -- mutation_check S9B8 barrier merge_narrow_gep_keep || fail 'S9B8 was not caught'
mutation_result S9B8
prove_mutation 'S9B9: sign extend nested i1 GEP index' src/compiler/ir/opt/barrier.iyi \
  '      n = -1_i64 if inst.args[index].type.bits == 1 && n == 1_i64 # mutation S9-gep-i1-nested: sign-extend i1' \
  '      nil if inst.args[index].type.bits == 1 && n == 1_i64 # mutation S9-gep-i1-nested: sign-extend i1' \
  -- mutation_check S9B9 barrier merge_narrow_gep_keep || fail 'S9B9 was not caught'
mutation_result S9B9
prove_mutation 'S9B10: all selected destinations must be stack' src/compiler/ir/opt/barrier.iyi \
  '      return nil unless span # mutation S9-stack-all: every incoming operand must be stack-backed' \
  '      next unless span # mutation S9-stack-all: every incoming operand must be stack-backed' \
  -- mutation_check S9B10 barrier ambiguous_stack_keep || fail 'S9B10 was not caught'
mutation_result S9B10
prove_mutation 'S9B11: barrier begin call is direct' src/compiler/ir/opt/barrier.iyi \
  '    return nil unless direct_call?(begin_block.insts[0], @begin_fn, 0) # mutation S9-sequence-shape: begin must be direct' \
  '    return nil if false # mutation S9-sequence-shape: begin must be direct' \
  -- mutation_check S9B11 barrier incomplete_indirect_keep || fail 'S9B11 was not caught'
mutation_result S9B11
prove_mutation 'S9B12: constant stores must be tight' src/compiler/ir/opt/barrier.iyi \
  '        return false unless type && type.tight # mutation S9-constant-tight: padding is not a constant store' \
  '        return false unless type # mutation S9-constant-tight: padding is not a constant store' \
  -- mutation_check S9B12 barrier constant_padding_keep || fail 'S9B12 was not caught'
mutation_result S9B12
prove_mutation 'S9B13: memset removal only for zero bytes' src/compiler/ir/opt/barrier.iyi \
  '        return false unless store.aux.as(IntrinsicAux).id == IntrinsicId::Memset && int_value(store.args[1]) == 0_i64 # mutation S9-memset-byte: only zero fill is pointer-free' \
  '        return false unless store.aux.as(IntrinsicAux).id == IntrinsicId::Memset # mutation S9-memset-byte: only zero fill is pointer-free' \
  -- mutation_check S9B13 barrier memset_nonzero_keep || fail 'S9B13 was not caught'
mutation_result S9B13
prove_mutation 'S9B14: constant coverage uses shade base' src/compiler/ir/opt/barrier.iyi \
  '      return false unless length > 0_i64 && dest && dest.base == shade.base' \
  '      return false unless length > 0_i64 && dest' \
  -- mutation_check S9B14 barrier constant_outside_keep || fail 'S9B14 was not caught'
mutation_result S9B14
prove_mutation 'S9B15: constant stores stay in shade' src/compiler/ir/opt/barrier.iyi \
  '      return false unless dest.offset >= shade.offset && dest.offset <= finish && length <= finish - dest.offset # mutation S9-constant-contained: stores stay within the shade' \
  '      return false if false # mutation S9-constant-contained: stores stay within the shade' \
  -- mutation_check S9B15 barrier constant_outside_keep || fail 'S9B15 was not caught'
mutation_result S9B15
prove_mutation 'S9B16: constant coverage cannot skip bytes' src/compiler/ir/opt/barrier.iyi \
  '      return false if range.first > cursor # mutation S9-constant-gap: coverage cannot skip bytes' \
  '      return false if false # mutation S9-constant-gap: coverage cannot skip bytes' \
  -- mutation_check S9B16 barrier constant_gap_keep || fail 'S9B16 was not caught'
mutation_result S9B16
prove_mutation 'S9B17: constant coverage reaches shade end' src/compiler/ir/opt/barrier.iyi \
  '    cursor == finish # mutation S9-constant-full: coverage must reach the end of the shade' \
  '    true # mutation S9-constant-full: coverage must reach the end of the shade' \
  -- mutation_check S9B17 barrier nonpointer_uncertain_keep || fail 'S9B17 was not caught'
mutation_result S9B17
prove_mutation 'S9B18: never merge across an observer call' src/compiler/ir/opt/barrier.iyi \
  '      return false unless inst.op == Op::Gep || inst.op == Op::BitCast # mutation S9-merge-call: no calls between brackets' \
  '      return false unless inst.op == Op::Gep || inst.op == Op::BitCast || inst.op == Op::Call # mutation S9-merge-call: no calls between brackets' \
  -- mutation_check S9B18 barrier merge_call_keep || fail 'S9B18 was not caught'
mutation_result S9B18
prove_mutation 'S9B19: merged shades share a base' src/compiler/ir/opt/barrier.iyi \
  '          break unless next_address && next_address.base == first_address.base && covered?(following, next_address) # mutation S9-merge-base: both shades share a base' \
  '          break unless next_address && covered?(following, next_address) # mutation S9-merge-base: both shades share a base' \
  -- mutation_check S9B19 barrier merge_other_object_keep || fail 'S9B19 was not caught'
mutation_result S9B19
prove_mutation 'S9B20: merged shades have no gap' src/compiler/ir/opt/barrier.iyi \
  '          break if next_lower > upper || next_upper < lower' \
  '          break if false' \
  -- mutation_check S9B20 barrier merge_gap_keep || fail 'S9B20 was not caught'
mutation_result S9B20
prove_mutation 'S9B21: first merge address must be inbounds' src/compiler/ir/opt/barrier.iyi \
  '          break if next_lower != lower && (!same_object || !next_address.inbounds) # mutation S9-merge-inbounds: differing addresses must stay in one object' \
  '          break if next_lower != lower && !next_address.inbounds # mutation S9-merge-inbounds: differing addresses must stay in one object' \
  -- mutation_check S9B21 barrier merge_non_inbounds_keep || fail 'S9B21 was not caught'
mutation_result S9B21
prove_mutation 'S9B22: second merge address must be inbounds' src/compiler/ir/opt/barrier.iyi \
  '          break if next_lower != lower && (!same_object || !next_address.inbounds) # mutation S9-merge-inbounds: differing addresses must stay in one object' \
  '          break if next_lower != lower && !same_object # mutation S9-merge-inbounds: differing addresses must stay in one object' \
  -- mutation_check S9B22 barrier merge_non_inbounds_keep || fail 'S9B22 was not caught'
mutation_result S9B22

prove_mutation 'S9R1: promotion is refused in a function that can return twice' src/compiler/ir/opt/escape.iyi \
  '  return false if function_returns_twice?(fn)' \
  '  nil if function_returns_twice?(fn)' \
  -- mutation_check S9R1 release returns_twice || fail 'S9R1 was not caught'
mutation_result S9R1
prove_mutation 'S9R2: the selective escape group repeats to a fixed point' src/compiler/ir/opt/pipeline.iyi \
  '&& gate_changed # mutation S9-escape-fixed-point' \
  '&& false # mutation S9-escape-fixed-point' \
  -- mutation_check S9R2 release nested_objects || fail 'S9R2 was not caught'
mutation_result S9R2
prove_mutation 'S9R3a: externally visible definitions are callback targets' src/compiler/ir/opt/escape.iyi \
  ' || (!fn.declaration? && fn.linkage != Linkage::Internal && fn.linkage != Linkage::Private)) # mutation S9-hub' \
  ' || false) # mutation S9-hub' \
  -- mutation_check S9R3a escape external_callback || fail 'S9R3a was not caught'
mutation_result S9R3a
prove_mutation 'S9R3b: assembly-named functions are address taken' src/compiler/ir/opt/escape.iyi \
  '@addresses[fn] = true # mutation S9-asm-address: assembly can name a function' \
  'nil # mutation S9-asm-address: assembly can name a function' \
  -- mutation_check S9R3b escape asm_callback || fail 'S9R3b was not caught'
mutation_result S9R3b
prove_mutation 'S9R8: an asm template names a function only as a whole symbol' src/compiler/ir/opt/effects.iyi \
  '  (b >= 48_u8 && b <= 57_u8) || (b >= 65_u8 && b <= 90_u8) || (b >= 97_u8 && b <= 122_u8) || b == 95_u8' \
  '  (b >= 48_u8 && b <= 57_u8) || (b >= 65_u8 && b <= 90_u8) || (b >= 97_u8 && b <= 122_u8)' \
  -- mutation_check S9R8 escape asm_substring_promote || fail 'S9R8 was not caught'
mutation_result S9R8
prove_mutation 'S9R8d: deadfn keeps only whole-symbol asm names' src/compiler/ir/opt/effects.iyi \
  '  (b >= 48_u8 && b <= 57_u8) || (b >= 65_u8 && b <= 90_u8) || (b >= 97_u8 && b <= 122_u8) || b == 95_u8' \
  '  (b >= 48_u8 && b <= 57_u8) || (b >= 65_u8 && b <= 90_u8) || (b >= 97_u8 && b <= 122_u8)' \
  -- mutation_check S9R8d deadfn asm_names || fail 'S9R8d was not caught'
mutation_result S9R8d
prove_mutation 'S9R9: a dotted name in an asm template is not looked up' src/compiler/ir/opt/effects.iyi \
  '    unusual.each do |fn|' \
  '    ([] of Function).each do |fn|' \
  -- mutation_check S9R9 deadfn asm_dotted || fail 'S9R9 was not caught'
mutation_result S9R9
prove_mutation 'S9R4a: a first GEP index of i1 true is sign-extended' src/compiler/ir/opt/escape.iyi \
  '    first = gep_index(inst.args[1]) # mutation S9-escape-gep-i1-first: sign-extend i1' \
  '    first = int_value(inst.args[1]) # mutation S9-escape-gep-i1-first: sign-extend i1' \
  -- mutation_check S9R4a escape header_i1_keep || fail 'S9R4a was not caught'
mutation_result S9R4a
prove_mutation 'S9R4b: a nested GEP index of i1 true is sign-extended' src/compiler/ir/opt/escape.iyi \
  '      index = gep_index(inst.args[k]) # mutation S9-escape-gep-i1-nested: sign-extend i1' \
  '      index = int_value(inst.args[k]) # mutation S9-escape-gep-i1-nested: sign-extend i1' \
  -- mutation_check S9R4b escape nested_i1_keep || fail 'S9R4b was not caught'
mutation_result S9R4b
prove_mutation 'S9R4c: a sizeof GEP index of i1 true is sign-extended' src/compiler/ir/opt/escape.iyi \
  '  return nil unless gep_index(gep.args[1]) == 1_i64 # mutation S9-sizeof-i1: GEP indices are signed' \
  '  return nil unless int_value(gep.args[1]) == 1_i64 # mutation S9-sizeof-i1: GEP indices are signed' \
  -- mutation_check S9R4c escape sizeof_i1_keep || fail 'S9R4c was not caught'
mutation_result S9R4c
prove_mutation 'S9R5a: a memset stays within the object' src/compiler/ir/opt/escape.iyi \
  '  return false unless target.low >= 0_i64 && target.high <= candidate.size && length >= 0_i64 && length <= candidate.size - target.high' \
  '  return false unless target.low >= 0_i64 # mutation S9-bulk-bound: the extent check is dropped' \
  -- mutation_check S9R5a escape memset_oversize_keep || fail 'S9R5a was not caught'
mutation_result S9R5a
prove_mutation 'S9R5b: a memcpy stays within the object' src/compiler/ir/opt/escape.iyi \
  '  return false unless target.low >= 0_i64 && target.high <= candidate.size && length >= 0_i64 && length <= candidate.size - target.high' \
  '  return false unless target.low >= 0_i64 # mutation S9-bulk-bound: the extent check is dropped' \
  -- mutation_check S9R5b escape memcpy_oversize_keep || fail 'S9R5b was not caught'
mutation_result S9R5b
prove_mutation 'S9R5c: a dereferenceable parameter stays within the object' src/compiler/ir/opt/escape.iyi \
  '      return false if attr.int_value > (candidate.size - span.high).to_u64' \
  '      nil if attr.int_value > (candidate.size - span.high).to_u64' \
  -- mutation_check S9R5c escape dereferenceable_oversize_keep || fail 'S9R5c was not caught'
mutation_result S9R5c
prove_mutation 'S9R5d: a store stays within the object' src/compiler/ir/opt/escape.iyi \
  '    return false if span.high > candidate.size || info.store > candidate.size - span.high' \
  '    nil if span.high > candidate.size || info.store > candidate.size - span.high' \
  -- mutation_check S9R5d escape out_of_bounds_store || fail 'S9R5d was not caught'
mutation_result S9R5d
prove_mutation 'S9R5e: a load stays within the object' src/compiler/ir/opt/escape.iyi \
  '    return false if span.high > candidate.size || info.store > candidate.size - span.high' \
  '    nil if span.high > candidate.size || info.store > candidate.size - span.high' \
  -- mutation_check S9R5e escape out_of_bounds_load || fail 'S9R5e was not caught'
mutation_result S9R5e
prove_mutation 'S9R5f: existing allocas count against the frame budget' src/compiler/ir/opt/escape.iyi \
  '    next unless inst.op == Op::Alloca' \
  '    next # mutation S9-frame-existing: existing allocas do not count' \
  -- mutation_check S9R5f escape existing_frame || fail 'S9R5f was not caught'
mutation_result S9R5f
prove_mutation 'S9R5g: a second candidate in a shared set poisons the first' src/compiler/ir/opt/escape.iyi \
  '      previous.bad = true' \
  '      nil # mutation S9-poison-previous: the first candidate of a shared set stays promotable' \
  -- mutation_check S9R5g escape mixed_candidates_unused_keep || fail 'S9R5g was not caught'
mutation_result S9R5g
prove_mutation 'S9R5h: a second candidate in a shared set is poisoned' src/compiler/ir/opt/escape.iyi \
  '      previous.bad = true
      candidate.bad = true' \
  '      previous.bad = true
      nil # mutation S9-poison-candidate: the second candidate of a shared set stays promotable' \
  -- mutation_check S9R5h escape mixed_candidates || fail 'S9R5h was not caught'
mutation_result S9R5h
# The rules of section 2d's last fixtures, one fault each.
prove_mutation 'UW1: a read of the bytes between a union'\''s tag and its payload is taken for one of a payload word' src/compiler/ir/opt/sroa.iyi \
  '      return stored && offset >= mod.layout.store_size(slot.type.fields[0]) && offset + size <= area # words-padding' \
  '      return offset >= mod.layout.store_size(slot.type.fields[0]) && offset + size <= area # words-padding' \
  -- mutation_check UW1 sroa union_words || fail 'UW1 was not caught'
mutation_result UW1
prove_mutation 'UW2: a read over two payload words is taken for one of the first' src/compiler/ir/opt/sroa.iyi \
  '    return at + size <= word && offset + size <= mod.layout.alloc_size(slot.type) # words-one-word' \
  '    return offset + size <= mod.layout.alloc_size(slot.type) # words-one-word' \
  -- mutation_check UW2 sroa union_words || fail 'UW2 was not caught'
mutation_result UW2
prove_mutation 'UW3: the high half of a payload word is read as the low one' src/compiler/ir/opt/sroa.iyi \
  '    value = new_inst(Op::LShr, word, [value, builder.const_int(word, place[1])] of Value) # words-read-shift' \
  '    value = new_inst(Op::LShr, word, [value, builder.const_int(word, 0_i64)] of Value) # words-read-shift' \
  -- mutation_check UW3 sroa union_words || fail 'UW3 was not caught'
mutation_result UW3
prove_mutation 'UW4: a narrow write leaves the bits it writes over set' src/compiler/ir/opt/sroa.iyi \
  '    kept = new_inst(Op::And, word, [old, builder.const_int(word, others)] of Value) # words-kept' \
  '    kept = new_inst(Op::And, word, [old, builder.const_int(word, -1_i64)] of Value) # words-kept' \
  -- mutation_check UW4 sroa union_words || fail 'UW4 was not caught'
mutation_result UW4
prove_mutation 'UW5: a load through a phi of slots goes ahead of a store to one of them' src/compiler/ir/opt/sroa.iyi \
  '      elsif writes_memory?(inst) || opaque?(inst) # slot-phi-written' \
  '      elsif opaque?(inst) # slot-phi-written' \
  -- mutation_check UW5 sroa slot_phi_written || fail 'UW5 was not caught'
mutation_result UW5
prove_mutation 'SO1: a field read of a phi of slots is sunk past a store to one of them' src/compiler/ir/opt/sroa.iyi \
  '    elsif writes_memory?(inst) || opaque?(inst) # phi-offset-written' \
  '    elsif opaque?(inst) # phi-offset-written' \
  -- mutation_check SO1 sroa slot_phi_offset_written || fail 'SO1 was not caught'
mutation_result SO1
prove_mutation 'SO2: a load through a phi of slots goes ahead of the invoke that writes one of them' src/compiler/ir/opt/sroa.iyi \
  '    !writes_memory?(last) && !opaque?(last) # phi-way-written' \
  '    true # phi-way-written' \
  -- mutation_check SO2 sroa slot_phi_invoke || fail 'SO2 was not caught'
mutation_result SO2
prove_mutation 'UW6: a field of a phi of structs is given for the wrong way in' src/compiler/ir/opt/sroa.iyi \
  '        scalar[0].add_incoming(value, from) # aggregate-phi-way' \
  '        scalar[0].add_incoming(ways[phi.targets[0]], from) # aggregate-phi-way' \
  -- mutation_check UW6 sroa aggregate_phi || fail 'UW6 was not caught'
mutation_result UW6
prove_mutation 'UW7: a word of an area kept as another type is read as if it were of its own' src/compiler/ir/opt/sroa.iyi \
  '        slot.area_punned = true if address.type != area || address.offset != start # area-word-of-its-type' \
  '        slot.area_punned = true if address.type != area && address.offset != start # area-word-of-its-type' \
  -- mutation_check UW7 sroa area_word || fail 'UW7 was not caught'
mutation_result UW7
prove_mutation 'UW8: the payload of a union of 32-bit words stays in memory' src/compiler/ir/opt/sroa.iyi \
  'payload.element_type.bits == 64 || payload.element_type.bits == 32)' \
  'payload.element_type.bits == 64 || payload.element_type.bits == 16)' \
  -- mutation_check UW8 sroa words_wasm32 || fail 'UW8 was not caught'
mutation_result UW8
prove_mutation 'KB1: what a shift may set is what its operand may' src/compiler/ir/opt/simplify.iyi \
  '    inst.op == Op::Shl ? from.unsafe_shl(k.as(Int64).to_i32) & all : from.unsafe_shr(k.as(Int64).to_i32) # possible-shift' \
  '    inst.op == Op::Shl ? from : from.unsafe_shr(k.as(Int64).to_i32) # possible-shift' \
  -- mutation_check KB1 simplify words || fail 'KB1 was not caught'
mutation_result KB1
prove_mutation 'KB2: the first side of an or goes though its bits are read' src/compiler/ir/opt/simplify.iyi \
  '      if (possible_bits(inst.args[0]) & read) == 0_u64 && droppable?(inst.args[0]) # read-side-first' \
  '      if droppable?(inst.args[0]) # read-side-first' \
  -- mutation_check KB2 simplify words || fail 'KB2 was not caught'
mutation_result KB2
prove_mutation 'KB3: a mask that cuts some of the bits goes' src/compiler/ir/opt/simplify.iyi \
  '    return value if (possible & ~mask) == 0_u64 # word-mask' \
  '    return value if possible != 0_u64 # word-mask' \
  -- mutation_check KB3 simplify words || fail 'KB3 was not caught'
mutation_result KB3
prove_mutation 'KB6: a field is what any insert of another field put' src/compiler/ir/opt/simplify.iyi \
  '      return from.as(Inst).args[1] if from.as(Inst).aux_int == inst.aux_int # extract-of-insert' \
  '      return from.as(Inst).args[1]  # extract-of-insert' \
  -- mutation_check KB6 simplify words || fail 'KB6 was not caught'
mutation_result KB6
prove_mutation 'KB7: times a half is a sum of the value with itself' src/compiler/ir/opt/simplify.iyi \
  '    two = inst.type.float32? ? 1073741824_i64 : 4611686018427387904_i64 # float-two' \
  '    two = inst.type.float32? ? 1073741824_i64 : 4602678819172646912_i64 # float-two' \
  -- mutation_check KB7 simplify small_forms || fail 'KB7 was not caught'
mutation_result KB7
prove_mutation 'RC1: every divisor has an exact reciprocal' src/compiler/ir/opt/simplify.iyi \
  '    return nil unless bits & ((1_i64 << fraction) &- 1_i64) == 0_i64 # float-power-of-two' \
  '    return nil unless bits & 1_i64 == 0_i64 # float-power-of-two' \
  -- mutation_check RC1 simplify reciprocal_keep || fail 'RC1 was not caught'
mutation_result RC1
prove_mutation 'RC2: the reciprocal of 2^1023 is taken for zero' src/compiler/ir/opt/simplify.iyi \
  '    return nil unless exponent >= 1_i64 && exponent <= top - 2_i64 # float-normal-reciprocal' \
  '    return nil unless exponent >= 1_i64 && exponent <= top - 1_i64 # float-normal-reciprocal' \
  -- mutation_check RC2 simplify reciprocal_keep || fail 'RC2 was not caught'
mutation_result RC2
prove_mutation 'FN1: a float plus zero is itself' src/compiler/ir/opt/simplify.iyi \
  '              when Op::FAdd then below # float-plus-zero' \
  '              when Op::FAdd then 0_i64 # float-plus-zero' \
  -- mutation_check FN1 simplify float_neutral_keep || fail 'FN1 was not caught'
mutation_result FN1
prove_mutation 'FN2: a float less a zero below zero is itself' src/compiler/ir/opt/simplify.iyi \
  '              when Op::FSub then 0_i64 # float-less-zero' \
  '              when Op::FSub then below # float-less-zero' \
  -- mutation_check FN2 simplify float_neutral_keep || fail 'FN2 was not caught'
mutation_result FN2
prove_mutation 'TB1: every entry names the first address' src/compiler/ir/opt/tables.iyi \
  'build.const_int(types.int8, at.to_i64) } # table-entry-named' \
  'build.const_int(types.int8, 0_i64) } # table-entry-named' \
  -- mutation_check TB1 tables split || fail 'TB1 was not caught'
mutation_result TB1

prove_mutation 'TB2: a table something writes is split' src/compiler/ir/opt/tables.iyi \
  'return nil unless g.constant && g.linkage == Linkage::Internal' \
  'return nil unless g.linkage == Linkage::Internal' \
  -- mutation_check TB2 tables keep || fail 'TB2 was not caught'
mutation_result TB2

prove_mutation 'PL1: a NaN is no operand like another' src/compiler/ir/opt/pool.iyi \
  ' ? nil : value.as(Inst) # pool-nan' \
  ' ? value.as(Inst) : value.as(Inst) # pool-nan' \
  -- mutation_check PL1 pool x86 || fail 'PL1 was not caught'
mutation_result PL1
prove_mutation 'PL2: AArch64 reads what one instruction makes' src/compiler/ir/opt/pool.iyi \
  '  steps > 1 # pool-steps' \
  '  steps > 0 # pool-steps' \
  -- mutation_check PL2 pool arm || fail 'PL2 was not caught'
mutation_result PL2
prove_mutation 'PL3: a target with floats in its instructions reads them from memory' src/compiler/ir/opt/pool.iyi \
  '  return false unless machine == "x86_64" || machine == "aarch64" # pool-targets' \
  '  # pool-targets' \
  -- mutation_check PL3 pool wasm_keep || fail 'PL3 was not caught'
mutation_result PL3
prove_mutation 'PL4: the constant stays the first operand' src/compiler/ir/opt/pool.iyi \
  ' && !float_constant(inst.args[1]) # pool-second' \
  ' && false # pool-second' \
  -- mutation_check PL4 pool x86 || fail 'PL4 was not caught'
mutation_result PL4
prove_mutation 'TG1: a side entered from elsewhere takes a known tag'\''s way' src/compiler/ir/opt/cfg_simplify.iyi \
  '    return false if sides.any? { |side| side == block || side.preds.size != 1 } # tag-one-way-in' \
  '    return false if sides.any? { |side| side == block } # tag-one-way-in' \
  -- mutation_check TG1 cfg-simplify tags_keep || fail 'TG1 was not caught'
mutation_result TG1
prove_mutation 'TG2: a value read behind both sides is taken for the first side'\''s' src/compiler/ir/opt/cfg_simplify.iyi \
  '        return false if side < 0 # tag-behind-a-side' \
  '        side = 0 if side < 0 # tag-behind-a-side' \
  -- mutation_check TG2 cfg-simplify tags_keep || fail 'TG2 was not caught'
mutation_result TG2
prove_mutation 'TG3: each side reads what the first way in brought' src/compiler/ir/opt/cfg_simplify.iyi \
  '            taken[n].add_incoming(phis[n].args[phis[n].targets.index(from).as(Int32)], from) # tag-way-value' \
  '            taken[n].add_incoming(phis[n].args[0], from) # tag-way-value' \
  -- mutation_check TG3 cfg-simplify tags || fail 'TG3 was not caught'
mutation_result TG3
prove_mutation 'FP1: the last call'\''s constant is every call'\''s' src/compiler/ir/opt/deadfn.iyi \
  '        elsif !passed_constant?(value) || !(before.nil? || same_constant?(before, value)) # fixed-params-one' \
  '        elsif !passed_constant?(value) || before == value # fixed-params-one' \
  -- mutation_check FP1 fixed-params keep || fail 'FP1 was not caught'
mutation_result FP1
prove_mutation 'FP2: a function whose address is taken has its calls alone' src/compiler/ir/opt/deadfn.iyi \
  '  entered_otherwise(mod, live, [] of Function) # fixed-params-entered' \
  '   # fixed-params-entered' \
  -- mutation_check FP2 fixed-params keep || fail 'FP2 was not caught'
mutation_result FP2
prove_mutation 'FP3: a number of two words is passed as its low one' src/compiler/ir/opt/deadfn.iyi \
  '(value.as(Inst).op == Op::ConstInt && value.type.bits <= 64) # fixed-params-one-word' \
  'value.as(Inst).op == Op::ConstInt # fixed-params-one-word' \
  -- mutation_check FP3 fixed-params wide_keep || fail 'FP3 was not caught'
mutation_result FP3
prove_mutation 'FP4: the calls the back end makes of memcpy go unseen' src/compiler/ir/opt/deadfn.iyi \
  ' || memory_routine?(fn) # entered-memory-routine' \
  ' # entered-memory-routine' \
  -- mutation_check FP4 fixed-params memory_routine || fail 'FP4 was not caught'
mutation_result FP4
prove_mutation 'WM1: a signed step that may leave its type is a wrap around' src/compiler/ir/opt/ifconv.iyi \
  '    next unless phi.args[at] == sum && (sum.args[0] == x || sum.args[1] == x) && signed_same?(test.args[0], x) # wrap-same-index' \
  '    next unless phi.args[at] == sum && (sum.args[0] == x || sum.args[1] == x) && true # wrap-same-index' \
  -- mutation_check WM1 ifconv wrap_keep || fail 'WM1 was not caught'
mutation_result WM1
prove_mutation 'WM2: the wrap around takes the sides the other way round' src/compiler/ir/opt/ifconv.iyi \
  '    value = new_inst(Op::Select, phi.type, side == 0 ? [test, plain, x] of Value : [test, x, plain] of Value) # wrap-side' \
  '    value = new_inst(Op::Select, phi.type, side == 1 ? [test, plain, x] of Value : [test, x, plain] of Value) # wrap-side' \
  -- mutation_check WM2 ifconv wrap || fail 'WM2 was not caught'
mutation_result WM2
prove_mutation 'GL1: an array'\''s fields are read ahead of the check that there is an array' src/compiler/ir/opt/licm.iyi \
  '      elsif term.op == Op::CondBr && index_check?(term.args[0]) # object-way-check' \
  '      elsif term.op == Op::CondBr && true # object-way-check' \
  -- mutation_check GL1 licm guard_keep || fail 'GL1 was not caught'
mutation_result GL1
prove_mutation 'GL2: the test ahead of a loop leaves where the loop is entered' src/compiler/ir/opt/licm.iyi \
  '    before.insts << new_inst(Op::CondBr, term.type, [known] of Value, 0_i64, nil, into == 0 ? [first, never] : [never, first]) # guard-side' \
  '    before.insts << new_inst(Op::CondBr, term.type, [known] of Value, 0_i64, nil, into == 1 ? [first, never] : [never, first]) # guard-side' \
  -- mutation_check GL2 licm guard || fail 'GL2 was not caught'
mutation_result GL2
prove_mutation 'GL3: the way past a loop hands on a value of the loop'\''s head' src/compiler/ir/opt/licm.iyi \
  '        inst.args << (values[inst.args[k]]? || inst.args[k]) # guard-way-value' \
  '        inst.args << inst.args[k] # guard-way-value' \
  -- mutation_check GL3 licm guard || fail 'GL3 was not caught'
mutation_result GL3
prove_mutation 'GL4: a value of the head is read where two ways out meet' src/compiler/ir/opt/licm.iyi \
  '            return false if reaches?(@cfg.index(leave), at, head) # guard-other-ways-out' \
  '            break if reaches?(@cfg.index(leave), at, head) # guard-other-ways-out' \
  -- mutation_check GL4 licm guard_keep || fail 'GL4 was not caught'
mutation_result GL4
prove_mutation 'RD1: a factor that changes in the loop is taken for one that does not' src/compiler/ir/opt/reduce.iyi \
  '    at.nil? || !inside?(at.as(Int32)) # reduce-invariant' \
  '    true # reduce-invariant' \
  -- mutation_check RD1 reduce keep || fail 'RD1 was not caught'
mutation_result RD1
prove_mutation 'RD2: a difference on top of the product is taken for a sum' src/compiler/ir/opt/reduce.iyi \
  '        start = new_inst(inst.op, type,' \
  '        start = new_inst(inst.op == Op::Sub ? Op::Add : inst.op, type,' \
  -- mutation_check RD2 reduce linear || fail 'RD2 was not caught'
mutation_result RD2
prove_mutation 'RD3: a loop that calls gets a counter' src/compiler/ir/opt/reduce.iyi \
  '      return [] of Int32 if @cfg.block(at).insts.any? { |inst| inst.op == Op::Call || inst.op == Op::Invoke } # reduce-call
' \
  '' \
  -- mutation_check RD3 reduce keep || fail 'RD3 was not caught'
mutation_result RD3
prove_mutation 'RD5: a counter that saves no instruction is made' src/compiler/ir/opt/reduce.iyi \
  '        next if spine.size < 3 # reduce-worth' \
  '        next if spine.size < 2 # reduce-worth' \
  -- mutation_check RD5 reduce keep || fail 'RD5 was not caught'
mutation_result RD5
prove_mutation 'RD4: the counter steps by the step alone' src/compiler/ir/opt/reduce.iyi \
  '      stride = new_inst(Op::Mul, type, [r.step, factor] of Value) # reduce-stride' \
  '      stride = new_inst(Op::Mul, type, [r.step, r.step] of Value) # reduce-stride' \
  -- mutation_check RD4 reduce product || fail 'RD4 was not caught'
mutation_result RD4
prove_mutation 'RD6: what a product is taken from is taken from it' src/compiler/ir/opt/reduce.iyi \
  '      break if user.op == Op::Sub && index != 0 # reduce-taken-from
' \
  '' \
  -- mutation_check RD6 reduce keep || fail 'RD6 was not caught'
mutation_result RD6
prove_mutation 'RD7: a counter whose sum takes a sign extension is made' src/compiler/ir/opt/reduce.iyi \
  '      next unless phi.type.bits >= @least # reduce-narrow
' \
  '' \
  -- mutation_check RD7 reduce narrow || fail 'RD7 was not caught'
mutation_result RD7
prove_mutation 'DV1: a multiplier is taken for an exact one before its error is small enough' src/compiler/ir/opt/prove.iyi \
  '    if over * most < power # divide-exact' \
  '    if over * (most >> 3) < power # divide-exact' \
  -- mutation_check DV1 divide known || fail 'DV1 was not caught'
mutation_result DV1
prove_mutation 'DV2: an unsigned division takes the signed form' src/compiler/ir/opt/prove.iyi \
  '      return nil unless inst.op == Op::SDiv || inst.op == Op::SRem # divide-unsigned-sign' \
  '      return nil unless inst.op != Op::SDiv || inst.op != Op::SRem # divide-unsigned-sign' \
  -- mutation_check DV2 divide keep || fail 'DV2 was not caught'
mutation_result DV2
prove_mutation 'DV3: a negative quotient is rounded down' src/compiler/ir/opt/prove.iyi \
  '      below = new_inst(Op::LShr, i64, [wide, @builder.const_int(i64, 63_i64)] of Value) # divide-toward-zero' \
  '      below = new_inst(Op::LShr, i64, [wide, @builder.const_int(i64, 62_i64)] of Value) # divide-toward-zero' \
  -- mutation_check DV3 divide known || fail 'DV3 was not caught'
mutation_result DV3
prove_mutation 'PR1: a recurrence is in a range that its step leaves' src/compiler/ir/opt/prove.iyi \
  '      return range if wider.lo == range.as(Interval).lo && wider.hi == range.as(Interval).hi # prove-recurring-closed' \
  '      return range if wider.hi == range.as(Interval).hi # prove-recurring-closed' \
  -- mutation_check PR1 prove unsigned_wrap_keep || fail 'PR1 was not caught'
mutation_result PR1
prove_mutation 'PR2: a recurrence'\''s sum may wrap' src/compiler/ir/opt/prove.iyi \
  '      return base(value) unless checked && sum.lo <= hi && sum.hi >= lo # prove-recurring-checked' \
  '      return base(value) unless sum.lo <= hi && sum.hi >= lo # prove-recurring-checked' \
  -- mutation_check PR2 prove unsigned_wrap_keep || fail 'PR2 was not caught'
mutation_result PR2
prove_mutation 'PR3: a remainder of a negative value is not negative' src/compiler/ir/opt/prove.iyi \
  '      return Interval.new(0_i64, a.hi < by - 1_i64 ? a.hi : by - 1_i64) if !a.nil? && a.lo >= 0_i64 && a.lo <= a.hi # prove-recurring-sign' \
  '      return Interval.new(0_i64, a.hi < by - 1_i64 ? a.hi : by - 1_i64) if !a.nil? && a.lo <= a.hi # prove-recurring-sign' \
  -- mutation_check PR3 prove recurring || fail 'PR3 was not caught'
mutation_result PR3
prove_mutation 'PR4: an upper end that wraps is one' src/compiler/ir/opt/prove.iyi \
  '    return nil unless from.lo <= from.hi && add_fits?(from.lo, step, lo, hi) && add_fits?(from.hi, step, lo, hi) # prove-derived-fits' \
  '    return nil unless from.lo <= from.hi && add_fits?(from.lo, step, lo, hi) && true # prove-derived-fits' \
  -- mutation_check PR4 prove derived || fail 'PR4 was not caught'
mutation_result PR4
prove_mutation 'FA1: a sum is above its start though nobody asked whether it wrapped' src/compiler/ir/opt/prove.iyi \
  '      return 0 unless kept_whole?(pair) # prove-beside-checked' \
  '      kept_whole?(pair) # prove-beside-checked' \
  -- mutation_check FA1 prove full_array_keep || fail 'FA1 was not caught'
mutation_result FA1
prove_mutation 'FA2: a sum that may wrap is above its start' src/compiler/ir/opt/prove.iyi \
  '    elsif (inst.aux_int & 2_i64) == 0_i64 # prove-beside-nsw' \
  '    elsif false # prove-beside-nsw' \
  -- mutation_check FA2 prove full_array_keep || fail 'FA2 was not caught'
mutation_result FA2
prove_mutation 'FA3: one more than what is at most a number is above it' src/compiler/ir/opt/prove.iyi \
  '    return 4 if step > 0_i64 && (order & 1) == 0 # prove-beside-above' \
  '    return 4 if step > 0_i64 # prove-beside-above' \
  -- mutation_check FA3 prove full_array_keep || fail 'FA3 was not caught'
mutation_result FA3
prove_mutation 'FA4: a full array is asked whether it has room for one more' src/compiler/ir/opt/prove.iyi \
  '    return -1 if beyond == 0' \
  '    return -1' \
  -- mutation_check FA4 prove full_array || fail 'FA4 was not caught'
mutation_result FA4
prove_mutation 'PR5: a value too wide for a type comes back from it whole' src/compiler/ir/opt/prove.iyi \
  '    return range.lo >= min_int(bits) && range.hi <= max_int(bits) if wide.as(Inst).op == Op::SExt # prove-round-trip' \
  '    return range.lo >= min_int(bits) && range.hi >= 0_i64 if wide.as(Inst).op == Op::SExt # prove-round-trip' \
  -- mutation_check PR5 prove round_trip || fail 'PR5 was not caught'
mutation_result PR5
prove_mutation 'SS11: a copy of a part of a slot makes the two one' src/compiler/ir/opt/stack_share.iyi \
  '    return -1 unless to.offset == 0_i64 && from.offset == 0_i64 && size == @slots[to.slots[0]].size && size <= @slots[from.slots[0]].size # stack-share-twin' \
  '    return -1 unless to.offset == 0_i64 && from.offset == 0_i64 && (size.nil? || size > 0_i64) && size <= @slots[from.slots[0]].size # stack-share-twin' \
  -- mutation_check SS11 stack-share twin_keep || fail 'SS11 was not caught'
mutation_result SS11
prove_mutation 'SS12: the source of a copy is written while the copy is read' src/compiler/ir/opt/stack_share.iyi \
  '          parted = access.source >= 0 && !set?(row, access.source) # stack-share-twin-kept' \
  '          parted = access.source >= 0 && true # stack-share-twin-kept' \
  -- mutation_check SS12 stack-share twin_keep || fail 'SS12 was not caught'
mutation_result SS12
prove_mutation 'SS13: a slot copied onto itself is not needed above the copy' src/compiler/ir/opt/stack_share.iyi \
  '      size = nil if from && address.slots.any? { |slot| from.slots.includes?(slot) } # stack-share-onto-itself' \
  '      nil # stack-share-onto-itself' \
  -- mutation_check SS13 stack-share onto_itself_keep || fail 'SS13 was not caught'
mutation_result SS13
prove_mutation 'TH9: each copy of a run has what the first way in brought' src/compiler/ir/opt/thread.iyi \
  '          arg = inst.args[inst.targets.index(n == 0 ? pred : run[n - 1]).as(Int32)] # thread-run-way' \
  '          arg = inst.args[0] # thread-run-way' \
  -- mutation_check TH9 thread run || fail 'TH9 was not caught'
mutation_result TH9
prove_mutation 'TH10: a side entered from elsewhere takes a copy of the run' src/compiler/ir/opt/thread.iyi \
  '    return false if join.preds.size > THREAD_WAYS || branch.targets.any? { |t| t.loop_id != 0 || t.preds.size != 1 || run.includes?(t) } # thread-run-sides' \
  '    return false if join.preds.size > THREAD_WAYS || branch.targets.any? { |t| t.loop_id != 0 || run.includes?(t) } # thread-run-sides' \
  -- mutation_check TH10 thread known_keep || fail 'TH10 was not caught'
mutation_result TH10
prove_mutation 'TH11: a loop'\''s head is copied out of its loop' src/compiler/ir/opt/thread.iyi \
  '    return false if join.preds.any? { |p| @dom.dominates?(at, place(p)) } # thread-run-loop' \
  '    nil if join.preds.any? { |p| @dom.dominates?(at, place(p)) } # thread-run-loop' \
  -- mutation_check TH11 thread run_keep || fail 'TH11 was not caught'
mutation_result TH11
prove_mutation 'TH12: the way into a copied run answers for what lies behind the other side' src/compiler/ir/opt/thread.iyi \
  '      @copied[copy] = block # thread-run-copies' \
  '      @copied[copy] = block if n == run.size - 1 # thread-run-copies' \
  -- mutation_check TH12 thread run_twice || fail 'TH12 was not caught'
mutation_result TH12
prove_mutation 'TH13: a phi that lost a way keeps the use it had there' src/compiler/ir/opt/thread.iyi \
  '      phi.args.each_with_index { |_, n| @du.remove(phi, n) } # thread-uses-kept' \
  '      nil # thread-uses-kept' \
  -- mutation_check TH13 thread run_after_copy || fail 'TH13 was not caught'
mutation_result TH13
prove_mutation 'TH14: all behind the block a copied side is entered from is behind the side' src/compiler/ir/opt/thread.iyi \
  '    return side == block if @copied.has_key?(side) # thread-behind-a-copy' \
  '    nil # thread-behind-a-copy' \
  -- mutation_check TH14 thread run_behind_copy || fail 'TH14 was not caught'
mutation_result TH14
prove_mutation 'LB1: a loop down to zero stops a turn too early or late' src/compiler/ir/opt/bounds.iyi \
  '    need(apart, 1_i64, or_same ? -1_i64 : 0_i64) # bounds-or-same' \
  '    need(apart, 1_i64, or_same ? -2_i64 : 0_i64) # bounds-or-same' \
  -- mutation_check LB1 bounds walk || fail 'LB1 was not caught'
mutation_result LB1
prove_mutation 'LB2: of two limits the farther one is taken' src/compiler/ir/opt/bounds.iyi \
  '      nearer = put(at, Op::ICmp, @mod.types.int1, [one, total] of Value, order) # bounds-nearest' \
  '      nearer = put(at, Op::ICmp, @mod.types.int1, [total, one] of Value, order) # bounds-nearest' \
  -- mutation_check LB2 bounds walk || fail 'LB2 was not caught'
mutation_result LB2
prove_mutation 'LB3: a loop that has to run as it was runs its copy to the end' src/compiler/ir/opt/bounds.iyi \
  '    begins.each { |asked| made.only << {below_zero(asked), true, never} } # bounds-none' \
  '    begins.each { |asked| made.only << {below_zero(asked), true, number(@loop.step > 0_i64 ? 9223372036854775807_i64 : -9223372036854775807_i64 - 1_i64)} } # bounds-none' \
  -- mutation_check LB3 bounds walk || fail 'LB3 was not caught'
mutation_result LB3
prove_mutation 'LB4: the loop behind its copy begins again' src/compiler/ir/opt/bounds.iyi \
  '      pair[0].args[at] = value(pair[0]) # bounds-goes-on' \
  '      pair[0].args[at] = pair[0].args[at] # bounds-goes-on' \
  -- mutation_check LB4 bounds walk || fail 'LB4 was not caught'
mutation_result LB4
prove_mutation 'LB5: a sum that may wrap on its way is taken for one that does not' src/compiler/ir/opt/bounds.iyi \
  '      return false if grown.nil? || !need(grown, 1_i64, side == 0 ? -2147483648_i64 : -2147483649_i64) # bounds-gathers-room' \
  '      return false if grown.nil? || !need(grown, 1_i64, side == 0 ? -2147483700_i64 : -2147483701_i64) # bounds-gathers-room' \
  -- mutation_check LB5 bounds walk || fail 'LB5 was not caught'
mutation_result LB5
prove_mutation 'LB6: a block that several cases of a switch leave for takes a value from each' src/compiler/ir/opt/bounds.iyi \
  '        join(target, from, into) unless joined.includes?(target) # bounds-joins-once' \
  '        join(target, from, into) # bounds-joins-once' \
  -- mutation_check LB6 bounds walk || fail 'LB6 was not caught'
mutation_result LB6
prove_mutation 'PK1: a test without signs is taken for one with them' src/compiler/ir/opt/pack.iyi \
  '    return false unless asked == IntPredicate::SLT.value.to_i64 || asked == IntPredicate::SLE.value.to_i64 || asked == IntPredicate::NE.value.to_i64 # pack-test' \
  '    return false unless asked == IntPredicate::SLT.value.to_i64 || asked == IntPredicate::SLE.value.to_i64 || asked == IntPredicate::NE.value.to_i64 || asked == IntPredicate::ULT.value.to_i64 # pack-test' \
  -- mutation_check PK1 pack lanes_keep || fail 'PK1 was not caught'
mutation_result PK1
prove_mutation 'PK2: an element is read before the turn ahead of it has written it' src/compiler/ir/opt/pack.iyi \
  '          return nil if apart > 0_i64 && apart < lanes.to_i64 # pack-meets' \
  '          return nil if false # pack-meets' \
  -- mutation_check PK2 pack lanes_keep || fail 'PK2 was not caught'
mutation_result PK2
prove_mutation 'PK3: two buffers are taken to lie apart when they do not' src/compiler/ir/opt/pack.iyi \
  '      one = put(room, Op::ICmp, i1, [ahead, number((@lanes * pair[0].size - 1).to_i64)] of Value, IntPredicate::UGE.value.to_i64) # pack-apart' \
  '      one = put(room, Op::ICmp, i1, [ahead, number((@lanes - 1).to_i64)] of Value, IntPredicate::UGE.value.to_i64) # pack-apart' \
  -- mutation_check PK3 pack lanes || fail 'PK3 was not caught'
mutation_result PK3
prove_mutation 'PK4: the lanes that gather an and begin at nothing' src/compiler/ir/opt/pack.iyi \
  '      nothing = @builder.const_int(phi.type, gathered(phi) == Op::And.value.to_i64 ? -1_i64 : 0_i64) # pack-nothing-yet' \
  '      nothing = @builder.const_int(phi.type, gathered(phi) == Op::And.value.to_i64 ? 0_i64 : 0_i64) # pack-nothing-yet' \
  -- mutation_check PK4 pack lanes || fail 'PK4 was not caught'
mutation_result PK4
prove_mutation 'PK5: a vector of two bytes is made' src/compiler/ir/opt/pack.iyi \
  '    lanes * narrowest >= 32 ? lanes : 0 # pack-fills' \
  '    lanes # pack-fills' \
  -- mutation_check PK5 pack lanes_keep || fail 'PK5 was not caught'
mutation_result PK5
prove_mutation 'PK6: a sum of numbers of a quarter of its width is widened by halves' src/compiler/ir/opt/pack.iyi \
  'leaf.as(Inst).args[0].type.bits * 2 == phi.type.bits && ' '' \
  -- mutation_check PK6 pack widened || fail 'PK6 was not caught'
mutation_result PK6
prove_mutation 'PK7: a turn adds to the lanes what one of them climbs' src/compiler/ir/opt/pack.iyi \
  'turns = canonical(v.type.bits, by &* @lanes.to_i64)' 'turns = canonical(v.type.bits, by)' \
  -- mutation_check PK7 pack counted || fail 'PK7 was not caught'
mutation_result PK7
prove_mutation 'PK8: a difference of what climbs is taken for a sum' src/compiler/ir/opt/pack.iyi \
  'inst.op == Op::Add ? left &+ right : left &- right # pack-climbs-less' 'left &+ right # pack-climbs-less' \
  -- mutation_check PK8 pack counted || fail 'PK8 was not caught'
mutation_result PK8
prove_mutation 'PK9: a sum with what a turn reads is taken to climb' src/compiler/ir/opt/pack.iyi \
  '      return nil if (a.nil? && !outside?(inst.args[0])) || (b.nil? && !outside?(inst.args[1])) # pack-climbs-apart' '' \
  -- mutation_check PK9 pack counted_keep || fail 'PK9 was not caught'
mutation_result PK9
prove_mutation 'PK10: any call is taken for the one that gives the worker up' src/compiler/ir/opt/pack.iyi \
  'callee.is_a?(Function) && callee.as(Function).name == "__iyi_preempt" # pack-gives-up' 'callee.is_a?(Function) # pack-gives-up' \
  -- mutation_check PK10 pack counted_keep || fail 'PK10 was not caught'
mutation_result PK10
prove_mutation 'PK11: a check that asks for a word of the turn is taken with the body' src/compiler/ir/opt/pack.iyi \
  'return nil if home == @header # pack-check-apart' 'next if home == @header # pack-check-apart' \
  -- mutation_check PK11 pack counted_keep || fail 'PK11 was not caught'
mutation_result PK11
prove_mutation 'PA1: two fields of two bodies are taken to lie apart' src/compiler/ir/opt/pairs.iyi \
  'return false unless a.base == b.base # pairs-one-base' 'return true unless a.base == b.base # pairs-one-base' \
  -- mutation_check PA1 pack pairs_keep || fail 'PA1 was not caught'
mutation_result PA1
prove_mutation 'PA2: a pair asked for in the other order is taken for the one asked' src/compiler/ir/opt/pairs.iyi \
  'return nil unless lane.at == 0 && lane.pairing.second == b # pairs-lane-order' 'return nil unless lane.pairing.second == b || lane.pairing.first == b # pairs-lane-order' \
  -- mutation_check PA2 pack pairs || fail 'PA2 was not caught'
mutation_result PA2
prove_mutation 'PA3: the operands of a difference cross from one lane to the other' src/compiler/ir/opt/pairs.iyi \
  'if y.nil? && (op == Op::FAdd || op == Op::FMul) # pairs-swaps' 'if y.nil? # pairs-swaps' \
  -- mutation_check PA3 pack pairs_keep || fail 'PA3 was not caught'
mutation_result PA3
prove_mutation 'PA4: pairs that only copy are made' src/compiler/ir/opt/pairs.iyi \
  'arithmetic && gone > added # pairs-gain' 'gone > added # pairs-gain' \
  -- mutation_check PA4 pack pairs_keep || fail 'PA4 was not caught'
mutation_result PA4
prove_mutation 'PA5: the lanes taken out of a pair change places' src/compiler/ir/opt/pairs.iyi \
  '[made] of Value, k.to_i64) # pairs-which-lane' '[made] of Value, 1_i64 - k.to_i64) # pairs-which-lane' \
  -- mutation_check PA5 pack pairs || fail 'PA5 was not caught'
mutation_result PA5
prove_mutation 'PA6: fields a double apart are taken to be side by side' src/compiler/ir/opt/pairs.iyi \
  'other.offset == one.offset + 8_i64 # pairs-beside' 'other.offset == one.offset + 16_i64 # pairs-beside' \
  -- mutation_check PA6 pack pairs_keep || fail 'PA6 was not caught'
mutation_result PA6
prove_mutation 'TM1: a limit is divided towards zero' src/compiler/ir/opt/bounds.iyi \
  'ahead(Op::Add, i64, [cut, below] of Value)' 'cut' \
  -- mutation_check TM1 bounds times || fail 'TM1 was not caught'
mutation_result TM1
prove_mutation 'SK1: a raise tells what was written, not what was compared' src/compiler/ir/opt/sink.iyi \
  '        next if written || opaque?(inst) # sink-written' \
  '        next if opaque?(inst) # sink-written' \
  -- mutation_check SK1 sink raise_keep || fail 'SK1 was not caught'
mutation_result SK1
prove_mutation 'SK2: a value is made behind the phi that reads it' src/compiler/ir/opt/sink.iyi \
  '    return to if @cfg.preds(@to).size == 1 && to.insts[0].op != Op::Phi # sink-ahead-of-phi' \
  '    return to if @cfg.preds(@to).size == 1 # sink-ahead-of-phi' \
  -- mutation_check SK2 sink raise || fail 'SK2 was not caught'
mutation_result SK2
prove_mutation 'SK3: an address that leaves its base is made behind the call it is held over' src/compiler/ir/opt/sink.iyi \
  '        next if called && held_itself?(inst, @uses) # sink-held' \
  '        nil # sink-held' \
  -- mutation_check SK3 sink held_keep || fail 'SK3 was not caught'
mutation_result SK3
prove_mutation 'SK4: the number an address is made of is made behind the call' src/compiler/ir/opt/effects.iyi \
  '  number_of_address?(inst, uses, 4)      # held-sum' \
  '  false                                  # held-sum' \
  -- mutation_check SK4 sink held_keep || fail 'SK4 was not caught'
mutation_result SK4
prove_mutation 'SK5: a number an address is made of by one more step is made behind the call' src/compiler/ir/opt/effects.iyi \
  '(steps > 0 && !has_side_effects?(user)' '(steps > 9 && !has_side_effects?(user)' \
  -- mutation_check SK5 sink held_steps_keep || fail 'SK5 was not caught'
mutation_result SK5
prove_mutation 'SK6: the address of an element ahead of the one named is made twice' src/compiler/ir/opt/sink.iyi \
  '      next unless inst.op == Op::Gep && !leaves_base?(inst) && inst.args.count { |arg| int_value(arg).nil? } == 1 # apart-held' \
  '      next unless inst.op == Op::Gep && inst.args.count { |arg| int_value(arg).nil? } == 1 # apart-held' \
  -- mutation_check SK6 sink fields || fail 'SK6 was not caught'
mutation_result SK6
prove_mutation 'SK7: an address a phi reads is made ahead of the phi' src/compiler/ir/opt/sink.iyi \
  '          accesses = -1073741824 # apart-phi' \
  '          others = others + 1 # apart-phi' \
  -- mutation_check SK7 sink fields || fail 'SK7 was not caught'
mutation_result SK7
prove_mutation 'SK8: an access is given an address of its own' src/compiler/ir/opt/sink.iyi \
  '        if arg.is_a?(Inst) && arg.as(Inst).op == Op::Gep && !accessed_through?(user, k) && apart.has_key?(arg)' \
  '        if arg.is_a?(Inst) && arg.as(Inst).op == Op::Gep && apart.has_key?(arg)' \
  -- mutation_check SK8 sink fields || fail 'SK8 was not caught'
mutation_result SK8
prove_mutation 'SK9: a load is made behind a write' src/compiler/ir/opt/sink.iyi \
  '        written = true                                                                                                      # load-late-written' \
  '        nil                                                                                                      # load-late-written' \
  -- mutation_check SK9 sink load_late_keep || fail 'SK9 was not caught'
mutation_result SK9
prove_mutation 'SK10: an address that leaves its base is made behind a call' src/compiler/ir/opt/sink.iyi \
  'inst.op == Op::Gep && (!written || !leaves_base?(inst))) && # load-late-held' \
  'inst.op == Op::Gep) && # load-late-held' \
  -- mutation_check SK10 sink load_late_keep || fail 'SK10 was not caught'
mutation_result SK10
prove_mutation 'SK11: a load is made on every turn of a loop' src/compiler/ir/opt/sink.iyi \
  '        return false if p == to                                       # load-late-round' \
  '        nil                                       # load-late-round' \
  -- mutation_check SK11 sink load_late_keep || fail 'SK11 was not caught'
mutation_result SK11
prove_mutation 'SK12: a load passes a read that orders what follows' src/compiler/ir/opt/sink.iyi \
  '    writes_memory?(inst) || ordered_memory?(inst) # load-late-ordered' \
  '    writes_memory?(inst) # load-late-ordered' \
  -- mutation_check SK12 sink load_late_keep || fail 'SK12 was not caught'
mutation_result SK12
prove_mutation 'SK13: a load passes a write on the way' src/compiler/ir/opt/sink.iyi \
  'return false if seen.size == MOST_CROSSED || block_writes?(p) # load-late-crossed' \
  'return false if seen.size == MOST_CROSSED # load-late-crossed' \
  -- mutation_check SK13 sink load_late_keep || fail 'SK13 was not caught'
mutation_result SK13
prove_mutation 'SK18: a thread-local address is carried past a turn of a loop' src/compiler/ir/opt/sink.iyi \
  '            !thread_address?(inst.args[0])                                                                                  # load-late-thread' \
  '            true                                                                                  # load-late-thread' \
  -- mutation_check SK18 sink load_late_keep || fail 'SK18 was not caught'
mutation_result SK18
prove_mutation 'SK19: the first operand'"'"'s load takes the place of the one read from memory' src/compiler/ir/opt/sink.iyi \
  'at = at - 1 if second_in_place?(user, load, insts[at - 1], uses) # late-second' \
  '# late-second' \
  -- mutation_check SK19 sink second_load || fail 'SK19 was not caught'
mutation_result SK19
prove_mutation 'SK20: a word updated where it stands is read ahead of the other operand' src/compiler/ir/opt/sink.iyi \
  'store.op == Op::Store && store.args[1] == load.args[0] # late-back' \
  'false # late-back' \
  -- mutation_check SK20 sink second_load || fail 'SK20 was not caught'
mutation_result SK20
prove_mutation 'SK21: a way through a block of its own is looked up in the graph' src/compiler/ir/opt/sink.iyi \
  '      return !@put_between.has_key?(from) && @dom.dominates?(@to, @cfg.index(from)) # sink-known-way' \
  '      return @dom.dominates?(@to, @cfg.index(from)) # sink-known-way' \
  -- mutation_check SK21 sink between || fail 'SK21 was not caught'
mutation_result SK21
prove_mutation 'SK14: a load read besides the phi is joined' src/compiler/ir/opt/sink.iyi \
  ' && @uses.use_count(load) == 1 # join-alone' \
  ' # join-alone' \
  -- mutation_check SK14 sink load_join_keep || fail 'SK14 was not caught'
mutation_result SK14
prove_mutation 'SK15: a load is joined past the write behind it' src/compiler/ir/opt/sink.iyi \
  '        return false if writes_memory?(from[at]) || ordered_memory?(from[at]) # join-written' \
  '        nil # join-written' \
  -- mutation_check SK15 sink load_join_keep || fail 'SK15 was not caught'
mutation_result SK15
prove_mutation 'SK16: different fields are one field of a phi of bases' src/compiler/ir/opt/sink.iyi \
  'same = false if number.nil? || number != int_value(first.args[k]) # join-numbers' \
  'same = false if number.nil? # join-numbers' \
  -- mutation_check SK16 sink load_join_fields || fail 'SK16 was not caught'
mutation_result SK16
prove_mutation 'SK17: the joined phi is named where it stood' src/compiler/ir/opt/sink.iyi \
  '          inst.args[k] = @joined[inst.args[k]]? || inst.args[k] # join-renamed' \
  '          nil # join-renamed' \
  -- mutation_check SK17 sink load_join || fail 'SK17 was not caught'
mutation_result SK17
prove_mutation 'IN3: the fields handed by value take nothing off' src/compiler/ir/opt/inline.iyi \
  'return false unless loops.include?(block, home) && (cost <= 120 + 2 * handed || moved) # loop-site-handed' \
  'return false unless loops.include?(block, home) && moved # loop-site-handed' \
  -- mutation_check IN3 inline loop_site_handed inline || fail 'IN3 was not caught'
mutation_result IN3
prove_mutation 'IN4: a callee of one caller handed a struct stays a call in a loop' src/compiler/ir/opt/inline.iyi \
  'return false unless loops.include?(block, home) && (cost <= 120 + 2 * handed || moved) # loop-site-handed' \
  'return false unless loops.include?(block, home) && cost <= 120 + 2 * handed # loop-site-handed' \
  -- mutation_check IN4 inline loop_site_moved inline || fail 'IN4 was not caught'
mutation_result IN4
prove_mutation 'IN5: a call outside every loop takes the larger callee' src/compiler/ir/opt/inline.iyi \
  'return false unless loops.include?(block, home) && (cost <= 120 + 2 * handed || moved) # loop-site-handed' \
  'return false unless cost <= 120 + 2 * handed || moved # loop-site-handed' \
  -- mutation_check IN5 inline loop_site_handed inline || fail 'IN5 was not caught'
mutation_result IN5
prove_mutation 'IN6: a callee of one caller handed numbers alone is moved as one handed a struct' src/compiler/ir/opt/inline.iyi \
  'return false unless loops.include?(block, home) && (cost <= 120 + 2 * handed || moved) # loop-site-handed' \
  'return false unless loops.include?(block, home) && (cost <= 120 + 2 * handed || only_site) # loop-site-handed' \
  -- mutation_check IN6 inline loop_site_moved inline || fail 'IN6 was not caught'
mutation_result IN6
prove_mutation 'IN11: a moved callee is held to the caller limit of a copied one' src/compiler/ir/opt/inline.iyi \
  '  return false if instruction_count(fn) + growth > (moved ? 4000 : 3000) # caller-limit' \
  '  return false if instruction_count(fn) + growth > 3000 # caller-limit' \
  -- mutation_check IN11 inline loop_site_moved_far inline || fail 'IN11 was not caught'
mutation_result IN11
prove_mutation "IN12: the module's budget keeps a moved callee out" src/compiler/ir/opt/inline.iyi \
  '  return true if moved                                                   # moved-over-budget' \
  '  nil # moved-over-budget' \
  -- mutation_check IN12 inline loop_site_moved_far inline || fail 'IN12 was not caught'
mutation_result IN12
prove_mutation 'IN7: a recursive function takes the larger callee' src/compiler/ir/opt/inline.iyi \
  '    return false if may_recurse?(fn, graph) # loop-site-recursive' \
  '    nil # loop-site-recursive' \
  -- mutation_check IN7 inline loop_site_recursive inline || fail 'IN7 was not caught'
mutation_result IN7
prove_mutation 'IN8: a recursive function takes a callee that took one' src/compiler/ir/opt/inline.iyi \
  '  return false if grown && may_recurse?(fn, graph) # loop-site-grown' \
  '  nil # loop-site-grown' \
  -- mutation_check IN8 inline loop_site_recursive inline || fail 'IN8 was not caught'
mutation_result IN8
prove_mutation 'IN9: a call through a pointer is no recursion' src/compiler/ir/opt/inline.iyi \
  '  fn.blocks.any? { |block| block.insts.any? { |inst| through_pointer?(inst) } } # loop-site-pointer' \
  '  false # loop-site-pointer' \
  -- mutation_check IN9 inline loop_site_recursive inline || fail 'IN9 was not caught'
mutation_result IN9
prove_mutation 'IN10: a struct handed by value takes nothing off a call outside a loop' src/compiler/ir/opt/inline.iyi \
  '    unless cost <= 52 + handed                                                               # call-site-handed' \
  '    unless cost <= 52 # call-site-handed' \
  -- mutation_check IN10 inline call_site_handed inline || fail 'IN10 was not caught'
mutation_result IN10
prove_mutation 'TH15: a block inside a run is asked for the way into the run' src/compiler/ir/opt/thread.iyi \
  'inst.targets.index(n == 0 ? pred : run[n - 1])' \
  'inst.targets.index(pred)' \
  -- mutation_check TH15 thread run_phi || fail 'TH15 was not caught'
mutation_result TH15
# The runs of section 4c catch a broken copy with no golden at all: a store counted as having no effect is deleted,
# and the programs print other bytes.
optimized_mutation_check() {
  local status="$WORK/E2E.status" rc=0
  printf '2\n' >"$status"
  if ! build_driver "$MUTANT"; then
    echo 'mutant E2E did not build' >&2; cat "$WORK/build.log" >&2; return 2
  fi
  optimized_runs_check "$MUTANT" >"$WORK/e2e-mutant.log" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ]; then
    cat "$WORK/e2e-mutant.log" >&2; return 2
  fi
  printf '%s\n' "$rc" >"$status"
  return "$rc"
}
# 1 when a cycle built by the mutant's back end gives another answer or runs out of stack.
tailjump_run_check() {
  local label="$1" status="$WORK/$1.status" rc=0
  printf '2\n' >"$status"
  if ! ./bin/iyi build -o "$(native_path "$WORK/mutant-tool$EXE")" src/compiler/tools/compile_native.iyi >"$WORK/build.log" 2>&1; then
    echo "mutant $label did not build" >&2; cat "$WORK/build.log" >&2; return 2
  fi
  "$PY" "$(native_path "$REPO/bench/native_tailrec_flow.py")" "$(native_path "$WORK/mutant-tool$EXE")" "$NATIVE_TARGET" 0 400 >"$WORK/tailjump.log" 2>&1 || rc=$?
  tail -n 2 "$WORK/tailjump.log" >&2
  [ "$rc" -ne 1 ] || grep -Eq '^seed [0-9]+: |differ, exits' "$WORK/tailjump.log" || rc=2
  printf '%s\n' "$rc" >"$status"
  return "$rc"
}
if [ "$runs_optimized" -eq 1 ]; then
  prove_mutation 'E2E: stores without side effects, seen by running the optimized programs' src/compiler/ir/opt/effects.iyi \
    '  return true if i.op == Op::Store # mutation M2: stores have side effects' \
    '  return false if i.op == Op::Store # mutation M2: stores have side effects' \
    -- optimized_mutation_check || fail 'E2E was not caught'
  mutation_result E2E
fi
prove_mutation 'TR17: a callee hands out how deep the stack is' src/compiler/ir/opt/tailrec.iyi \
  'return false if reads_depth?(@mod, @fn) # tailrec-depth-read' \
  '# tailrec-depth-read' \
  -- mutation_check TR17 tailrec depth || fail 'TR17 was not caught'
mutation_result TR17
prove_mutation 'TR18: an address through two callees is none' src/compiler/ir/opt/tailrec.iyi \
  'source = true if inst.args[0].is_a?(Function) && answers_by_frame?(mod, inst.args[0].as(Function), depth + 1) # tailrec-depth-through' \
  '# tailrec-depth-through' \
  -- mutation_check TR18 tailrec depth || fail 'TR18 was not caught'
mutation_result TR18
prove_mutation 'TR19: a callee answers how deep it is by a test' src/compiler/ir/opt/tailrec.iyi \
  'return true if (last.op == Op::CondBr || last.op == Op::Switch) && kind == FRAME_NUMBER # tailrec-depth-tested' \
  '# tailrec-depth-tested' \
  -- mutation_check TR19 tailrec depth || fail 'TR19 was not caught'
mutation_result TR19
prove_mutation 'TR20: an order of two addresses of one frame tells a depth' src/compiler/ir/opt/tailrec.iyi \
  'found[inst] = true if (inst.op == Op::Sub || inst.op == Op::ICmp) && kinds.has_key?(inst.args[0]) && kinds.has_key?(inst.args[1]) # tailrec-depth-relative' \
  '# tailrec-depth-relative' \
  -- mutation_check TR20 tailrec frames || fail 'TR20 was not caught'
mutation_result TR20
prove_mutation 'TR21: a mask of the low bits tells a depth' src/compiler/ir/opt/tailrec.iyi \
  'low_bits?(inst.args[0]) || low_bits?(inst.args[1]) ? NO_ADDRESS : most # tailrec-depth-aligned' \
  'most # tailrec-depth-aligned' \
  -- mutation_check TR21 tailrec frames || fail 'TR21 was not caught'
mutation_result TR21
prove_mutation 'TR22: a test for null tells a depth' src/compiler/ir/opt/tailrec.iyi \
  'same = inst.aux_int == IntPredicate::EQ.value.to_i64 || inst.aux_int == IntPredicate::NE.value.to_i64 # tailrec-depth-ordered' \
  'same = false # tailrec-depth-ordered' \
  -- mutation_check TR22 tailrec frames || fail 'TR22 was not caught'
mutation_result TR22
prove_mutation 'TR1: a slot is read behind a write of it' src/compiler/ir/opt/tailrec.iyi \
  '      break if writes_memory?(inst) # tailrec-read-written' \
  '      # tailrec-read-written' \
  -- mutation_check TR1 tailrec loops || fail 'TR1 was not caught'
mutation_result TR1
prove_mutation 'TR2: a slot made each round is made once' src/compiler/ir/opt/tailrec.iyi \
  '(b != 0 || inst.arg_count != 0) # tailrec-slot-in-loop' \
  'inst.arg_count != 0 # tailrec-slot-in-loop' \
  -- mutation_check TR2 tailrec kept || fail 'TR2 was not caught'
mutation_result TR2
prove_mutation 'TR3: a division behind the call runs ahead of it' src/compiler/ir/opt/tailrec.iyi \
  '  return false if inst.op == Op::SDiv || inst.op == Op::UDiv || inst.op == Op::SRem || inst.op == Op::URem # tailrec-trap-ahead' \
  '  # tailrec-trap-ahead' \
  -- mutation_check TR3 tailrec kept || fail 'TR3 was not caught'
mutation_result TR3
prove_mutation 'TR4: a read behind the call runs ahead of it' src/compiler/ir/opt/tailrec.iyi \
  '  pure?(inst) # tailrec-pure-ahead' \
  '  true # tailrec-pure-ahead' \
  -- mutation_check TR4 tailrec kept || fail 'TR4 was not caught'
mutation_result TR4
prove_mutation 'TR5: two operations share the accumulator' src/compiler/ir/opt/tailrec.iyi \
  'site.op == op # tailrec-one-operation' \
  'true # tailrec-one-operation' \
  -- mutation_check TR5 tailrec loops || fail 'TR5 was not caught'
mutation_result TR5
prove_mutation 'TR6: a part put back in another place is the part' src/compiler/ir/opt/tailrec.iyi \
  ' && part.path.last == inst.aux_int # tailrec-same-place' \
  ' # tailrec-same-place' \
  -- mutation_check TR6 tailrec kept || fail 'TR6 was not caught'
mutation_result TR6
prove_mutation 'TR7: a result short of a part is whole' src/compiler/ir/opt/tailrec.iyi \
  'filled.all? { |f| f } ? nil : filled) # tailrec-every-part' \
  'nil) # tailrec-every-part' \
  -- mutation_check TR7 tailrec kept || fail 'TR7 was not caught'
mutation_result TR7
prove_mutation 'TR8: a second operation joins the chain' src/compiler/ir/opt/tailrec.iyi \
  '(known.op == Op::Call || known.op == inst.op) # tailrec-one-chain' \
  '(known.op == known.op) # tailrec-one-chain' \
  -- mutation_check TR8 tailrec kept || fail 'TR8 was not caught'
mutation_result TR8
prove_mutation 'TR9: an address of the frame goes anywhere' src/compiler/ir/opt/tailrec.iyi \
  'return false if slot.op == Op::Alloca && !kept?(@fn, slot, -1, false, 0) # tailrec-frame-escape' \
  '# tailrec-frame-escape' \
  -- mutation_check TR9 tailrec kept || fail 'TR9 was not caught'
mutation_result TR9
prove_mutation 'TR10: a written receiver is copied' src/compiler/ir/opt/tailrec.iyi \
  'kept?(@fn, @fn.param(index), index, true, 0) # tailrec-forward-reads' \
  'kept?(@fn, @fn.param(index), index, false, 0) # tailrec-forward-reads' \
  -- mutation_check TR10 tailrec kept || fail 'TR10 was not caught'
mutation_result TR10
prove_mutation 'TR11: the slot of the last round goes to another parameter' src/compiler/ir/opt/tailrec.iyi \
  '(position < 0 || position == k - 1) # tailrec-forward-position' \
  '(position < 0 || position != -2) # tailrec-forward-position' \
  -- mutation_check TR11 tailrec kept || fail 'TR11 was not caught'
mutation_result TR11
prove_mutation 'TR12: a callee that keeps the address is no matter' src/compiler/ir/opt/tailrec.iyi \
  'return false unless kept?(to, to.param(k - 1), k - 1, reads_only, depth + 1) # tailrec-callee-keeps' \
  '# tailrec-callee-keeps' \
  -- mutation_check TR12 tailrec kept || fail 'TR12 was not caught'
mutation_result TR12
prove_mutation 'TR13: a test that is not false for false joins by and' src/compiler/ir/opt/tailrec.iyi \
  'if bit_of(no) == 0_i64 # tailrec-false-stays-false' \
  'if true # tailrec-false-stays-false' \
  -- mutation_check TR13 tailrec kept || fail 'TR13 was not caught'
mutation_result TR13
prove_mutation 'TR14: a test that is not true for true joins by or' src/compiler/ir/opt/tailrec.iyi \
  'return nil unless bit_of(yes) == 1_i64 # tailrec-true-stays-true' \
  '# tailrec-true-stays-true' \
  -- mutation_check TR14 tailrec kept || fail 'TR14 was not caught'
mutation_result TR14
prove_mutation 'TR15: a read behind a test runs ahead of the call' src/compiler/ir/opt/tailrec.iyi \
  'return nil unless stays_ahead?(inst) # tailrec-way-pure' \
  '# tailrec-way-pure' \
  -- mutation_check TR15 tailrec kept || fail 'TR15 was not caught'
mutation_result TR15
prove_mutation 'TR16: a way reads the join its answer came through' src/compiler/ir/opt/tailrec.iyi \
  'chained.each_key { |value| values[value] = answer } # tailrec-answer-joined' \
  'values[call] = answer # tailrec-answer-joined' \
  -- mutation_check TR16 tailrec tested || fail 'TR16 was not caught'
mutation_result TR16
prove_mutation 'TJ1: a result that is worked on is jumped past' src/compiler/ir/opt/tailrec.iyi \
  'sites << site if site.op == Op::Call && site.result.nil? && site.call.type == @fn.function_type.return_type # tailjump-as-it-came' \
  'sites << site # tailjump-as-it-came' \
  -- mutation_check TJ1 tailjump kept || fail 'TJ1 was not caught'
mutation_result TJ1
prove_mutation 'TJ2: a frame whose address is kept is given up' src/compiler/ir/opt/tailrec.iyi \
  'fn.jump_free = TailRec.new(mod, fn).frame_is_free? # tailjump-frame-escape' \
  'fn.jump_free = true # tailjump-frame-escape' \
  -- mutation_check TJ2 tailjump kept || fail 'TJ2 was not caught'
mutation_result TJ2
prove_mutation 'TJ3: a slot of the frame is handed to a jump' src/compiler/ir/opt/tailrec.iyi \
  'next if reads # tailjump-slot-argument' \
  '# tailjump-slot-argument' \
  -- mutation_check TJ3 tailjump kept || fail 'TJ3 was not caught'
mutation_result TJ3
prove_mutation 'TJ4: a jump into another convention' src/compiler/ir/opt/tailrec.iyi \
  'return false unless to.cc == @fn.cc && aux.cc == to.cc && aux.fn_type == to.fn_type && !aux.fn_type.varargs? # tailjump-same-convention' \
  '# tailjump-same-convention' \
  -- mutation_check TJ4 tailjump kept || fail 'TJ4 was not caught'
mutation_result TJ4
prove_mutation 'TJ5: a call that leaves the cycle is jumped too' src/compiler/ir/opt/tailrec.iyi \
  'return false if aux.tail || to.jump_group != @fn.jump_group                                                  # tailjump-same-cycle' \
  'return false if aux.tail || to.declaration? # tailjump-same-cycle' \
  -- mutation_check TJ5 tailjump kept || fail 'TJ5 was not caught'
mutation_result TJ5
# The back end's half of a jump, seen by running the cycles it builds.
case "$NATIVE_TARGET" in
  x86_64-*)
    jump_isel=src/compiler/native/amd64/isel.iyi
    result_place='pending_val << @iyi_result_vreg # tail-jump-result-place'
    result_copy='pending_val << frame_address(@mf.frame.add_slot(@layout.alloc_size(i.type), @layout.abi_align(i.type)), 0_i64) # tail-jump-result-place' ;;
  *)
    jump_isel=src/compiler/native/aarch64/isel.iyi
    result_place='unless jumps # tail-jump-result-place'
    result_copy='if true # tail-jump-result-place' ;;
esac
prove_mutation 'TJ6: stack arguments of a jump run over the caller' "$jump_isel" \
  'return false if call.stack_bytes > @incoming_bytes # tail-jump-stack-room' \
  '# tail-jump-stack-room' \
  -- tailjump_run_check TJ6 || fail 'TJ6 was not caught'
mutation_result TJ6
prove_mutation 'TJ7: a jump hands a result its own frame' "$jump_isel" \
  "$result_place" \
  "$result_copy" \
  -- tailjump_run_check TJ7 || fail 'TJ7 was not caught'
mutation_result TJ7
echo '== 8. verdict'
if [ "$failed" -eq 0 ]; then
  echo 'ALL NATIVE OPT CHECKS PASSED!'
  exit 0
fi
echo 'SOME NATIVE OPT CHECKS FAILED'
exit 1

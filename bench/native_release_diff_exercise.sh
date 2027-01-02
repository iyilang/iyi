#!/usr/bin/env bash
# native_release_diff: the programs of bench/fixtures/release_diff, built by the hosted compiler and by the port's tool at
# the default tier, -O0 and --release, print the same stdout, write the same first line of stderr and exit with the same
# status. They are written for what the release tier and the amd64 back end do to a loop: compares fused into their
# branch (every width, a constant on either side, NaN), checked arithmetic, constant division and multiplication,
# indexed addresses over a frame slot, values kept across calls in caller-saved registers, pointers kept only in
# registers across allocations while the collector runs, array fields and elements read after stores, a panic and an
# overflow inside an optimised loop. Two hold inline asm (one the instructions programs use it for, one values that live
# over a statement that writes every register), and bench/native_asm_gen.py writes 8 more of its kind here.
#
#   1. the hosted compiler builds the port's tool
#   2. every program, at every tier, equals the hosted program's run, or the .out beside it
#   2c. on Linux x86_64, every loop of loop_shapes' turns_* functions turns by a conditional branch to a 16-byte
#      boundary (bench/loop_heads.py, which reads objdump's disassembly)
#   3. mutation proofs: each mutant of the tool is built and the programs it is meant to break are run again; a mutant
#      that every program still equals is not caught, and the proof fails
#
# RELEASE_DIFF_ALL=1 runs section 2 over every program of bench/fixtures and samples/iyi as well and prints the counts
# (programs the hosted compiler refuses or that do not repeat themselves are set aside; refusals by the port are listed,
# a difference stops the gate). RELEASE_DIFF_JOBS sets how many run at once (default 6).
#
#   bash bench/native_release_diff_exercise.sh
set -uo pipefail
export LC_ALL=C

REPO="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
# The triple the port's tool builds for on each host (its default is aarch64-apple-darwin everywhere), and the programs
# it writes are run here: a Linux x86_64 ELF, a macOS arm64 Mach-O, a Windows x86_64 PE.
case "$HOST_ID" in
  linux-x86_64) TRIPLE=x86_64-unknown-linux-gnu ;;
  darwin-arm64) TRIPLE=aarch64-apple-darwin ;;
  windows-x86_64) TRIPLE=x86_64-pc-windows-msvc ;;
  *)
    host_limited 'native_release_diff: the programs are built for and run on Linux x86_64, macOS arm64 and Windows x86_64'
    exit 0
    ;;
esac
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
. "$REPO/bench/lib/mutation.sh" || exit 1
cd "$REPO" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-release-diff.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
# Python starts it: on Windows bin/iyi is a shell script, which CreateProcess refuses (WinError 193).
[ ! -x "$REPO/.build/iyi.exe" ] || IYI="${IYI_COMPILER:-$REPO/.build/iyi.exe}"
FIX="$REPO/bench/fixtures/release_diff"
DIFF="$REPO/bench/native_release_diff.py"
TOOL="$WORK/tool$EXE"
unset IYI_PATH IYI_OPTS IYI_NATIVE_REGALLOC IYI_NATIVE_PEEPHOLE IYI_NATIVE_LIVENESS IYI_VERIFY_PASSES IYI_TIME_PASSES
export IYI_CACHE_DIR="$WORK/cache-build"
failures=0
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

build_tool() {
  "$IYI" build -o "$1" "$REPO/src/compiler/tools/compile_native.iyi" >"$WORK/build.log" 2>&1
}

echo '== 1. the hosted compiler builds the tool'
if ! build_tool "$TOOL"; then
  tail -n 20 "$WORK/build.log"
  fail 'the tool did not build'
  exit 1
fi

# diff_programs <tool> <tiers> <program name>...: 0 when every build equals the hosted run, 1 when one differs.
diff_programs() {
  local tool="$1" tiers="$2" name list=()
  shift 2
  for name in "$@"; do
    case "$name" in
      asm_generated_*) list+=("$(native_path "$WORK/asm/$name.iyi")") ;;
      *) list+=("$FIX/$name.iyi") ;;
    esac
  done
  "$PY" "$(native_path "$DIFF")" "$(native_path "$WORK/diff")" "$(native_path "$IYI")" "$(native_path "$tool")" "$(native_path "$REPO")" \
    --target "$TRIPLE" --exe "$EXE" --tiers "$tiers" --jobs 3 "${list[@]}"
}
ALL_PROGRAMS="array_alias caller_save gc_loop isel_edges overflow_loop panic_loop shrink_wrap memory_ops narrow_wrap rotates addr_fold store_imm coalesce_spill spill_rotate imm_add32 imm_sub32 imm_mul32 imm_add64 imm_sub64 imm_mul64 imm_uadd32 imm_usub32 imm_uadd64 imm_usub64 cold_cross gc_cold narrow_store zero_load narrow_conv globals_addend tls_fold tls_migrate pressure_frame idiom_loops idiom_overlap gc_idiom operand_forms loop_reload flag_tests address_forms carry_overflow deep_loops wide_float fma copy_runs copy_words word_forms carry_words turned_numbers masked_copies low_halves shifted_pairs raise_ways held_ahead held_kinds held_numbers held_store held_steps held_ways asm_live asm_instructions float_args loop_shapes literal_runs byte_fill limb_chains wide_shifts paired_divides pairs"
# The generated programs of inline asm, one a seed.
ASM_SEEDS="1 2 3 4 5 6 10 12"
case "$HOST_ARCH" in x86_64) ASM_ARCH=x86_64 ;; *) ASM_ARCH=aarch64 ;; esac
mkdir -p "$WORK/asm"
for seed in $ASM_SEEDS; do
  if ! "$PY" "$REPO/bench/native_asm_gen.py" "$ASM_ARCH" "$seed" 12 >"$WORK/asm/asm_generated_$seed.iyi"; then
    fail "bench/native_asm_gen.py writes no program for seed $seed"
  fi
done

echo '== 2. every program equals the hosted run at every tier'
if diff_programs "$TOOL" default,O0,release $ALL_PROGRAMS $(printf 'asm_generated_%s ' $ASM_SEEDS) >"$WORK/pristine.log" 2>&1; then
  cat "$WORK/pristine.log"
else
  cat "$WORK/pristine.log"
  fail 'a program differs from the hosted run, or did not build'
fi
if [ "${RELEASE_DIFF_ALL:-0}" = 1 ]; then
  echo '== 2b. every program of bench/fixtures and samples/iyi'
  { find "$REPO/bench/fixtures" -name '*.iyi' | sort; ls "$REPO"/samples/iyi/*.iyi; } >"$WORK/everything.txt"
  grep -v '^#' "$FIX/known_differences.txt" | awk '{ print "'"$REPO"'/bench/fixtures/" $1 }' | sort >"$WORK/known.txt"
  grep -vxFf "$WORK/known.txt" "$WORK/everything.txt" >"$WORK/all.txt"
  echo "$(wc -l <"$WORK/all.txt" | tr -d ' ') programs, $(wc -l <"$WORK/known.txt" | tr -d ' ') left out as known differences"
  if "$PY" "$(native_path "$DIFF")" "$(native_path "$WORK/diff-all")" "$(native_path "$IYI")" "$(native_path "$TOOL")" "$(native_path "$REPO")" \
      --target "$TRIPLE" --exe "$EXE" --jobs "${RELEASE_DIFF_JOBS:-6}" --list "$(native_path "$WORK/all.txt")" \
      --report "$(native_path "${RELEASE_DIFF_REPORT:-$WORK/report.txt}")"; then
    :
  else
    fail 'a program of the corpus differs from the hosted run'
  fi
fi

# The functions of loop_shapes whose loops have no cold block that jumps back: every branch back in them turns a loop.
HEADS=(::turns_plain ::turns_meet ::turns_nested ::turns_break ::turns_down ::turns_near_top ::turns_until ::turns_while_true ::turns_search)
# loop_heads <tool>: the fixture built by <tool> at --release, asked for its loops. 0 right, 1 wrong, 2 not asked.
loop_heads() {
  IYI_PATH="$REPO/src" "$1" "$FIX/loop_shapes.iyi" -o "$WORK/loop_shapes" --target "$TRIPLE" --pipeline typed --prelude --release >"$WORK/heads.build.log" 2>&1 ||
    { tail -n 20 "$WORK/heads.build.log"; return 2; }
  "$PY" "$REPO/bench/loop_heads.py" "$WORK/loop_shapes" "${HEADS[@]}" >"$WORK/heads.log" 2>&1
  local status=$?
  tail -n 4 "$WORK/heads.log"
  return "$status"
}
if [ "$HOST_ID" = linux-x86_64 ]; then
  echo '== 2c. loop heads of loop_shapes'
  loop_heads "$TOOL" || fail 'a loop of loop_shapes does not turn by a conditional branch to a 16-byte boundary'
fi

# A check for prove_mutation: build the mutant tool and run the programs it is meant to break. 1 = a difference is seen.
# The library's mutants are the programs' alone: a tool made of a broken library refuses them, which shows nothing.
mutant_differs() {
  local tiers="$1" status tool="$WORK/mutant$EXE"
  shift
  if [[ "$MUTANT_FILE" == src/iyi/* ]]; then
    tool="$TOOL"
  elif ! build_tool "$WORK/mutant"; then
    tail -n 20 "$WORK/build.log"
    return 2
  fi
  diff_programs "$tool" "$tiers" "$@" >"$WORK/mutant.log" 2>&1
  status=$?
  tail -n 3 "$WORK/mutant.log"
  [ "$status" -le 1 ] || return 2
  return "$status"
}
MUTATIONS_RUN=0
mutation() {
  # mutation <label> <file> <old> <new> <tiers> <program>...
  local label="$1" file="$2" old="$3" new="$4" tiers="$5"
  shift 5
  # The selector and peephole mutants are x86_64's: an arm64 host proves its own in native_isel_fold_exercise.
  case "$file" in
    */amd64/*|*/native/frame.iyi)
      if [ "$HOST_ARCH" != x86_64 ]; then
        host_limited "mutation $label: the amd64 selector is not this host's"
        return 0
      fi
      ;;
  esac
  # Shrink-wrapping is frame.iyi's lay_out; a Windows function is laid out by win64_lay_out (amd64/win64.iyi), which saves
  # the callee-saved registers it writes in its prologue (no shrink-wrapping), so the rule never runs there and its mutants change nothing.
  case "$file" in
    */native/frame.iyi)
      if [ "$HOST_OS" = windows ]; then
        host_limited "mutation $label: Windows frames are laid out by win64_lay_out, not by frame.iyi"
        return 0
      fi
      ;;
  esac
  # A register-allocation rule that only a register file small enough to spill or to run out of callee-saved registers
  # reaches: the programs of this gate do that on x86_64's sixteen registers and not on arm64's thirty-one, where the
  # mutant builds the same code. The rule has its own fixtures in native_regalloc_exercise.sh.
  if [ "${X86_PRESSURE:-0}" = 1 ] && [ "$HOST_ARCH" != x86_64 ]; then
    host_limited "mutation $label: these programs only put x86_64's register file under that pressure"
    return 0
  fi
  if [ "${X86_LOSES:-0}" = 1 ] && [ "$HOST_ARCH" != x86_64 ]; then
    host_limited "mutation $label: a buffer let go of is seldom lost on arm64; native_isel_fold proves the shape"
    return 0
  fi
  # The programs of this gate only put a copy's source in a register a System V call clobbers; the rule has its own
  # fixture for both conventions in native_regalloc_exercise.sh (peephole_call_clobber).
  if [ "${SYSV_REACH:-0}" = 1 ] && [ "$HOST_OS" = windows ]; then
    host_limited "mutation $label: these programs reach it only under the System V clobber set; native_regalloc proves both"
    return 0
  fi
  # A rule the programs of this gate do not reach, or do not show, in a Windows build: NOT_WINDOWS says why. Linux proves it.
  if [ -n "${NOT_WINDOWS:-}" ] && [ "$HOST_OS" = windows ]; then
    host_limited "mutation $label: $NOT_WINDOWS"
    return 0
  fi
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  MUTANT_FILE="$file"
  prove_mutation "$label" "$REPO/$file" "$old" "$new" -- mutant_differs "$tiers" "$@" || fail "$label was not caught"
}

echo '== 3. mutation proofs'
ISEL=src/compiler/native/amd64/isel.iyi
PEEP=src/compiler/native/amd64/peephole.iyi
ENCODE=src/compiler/native/amd64/encode_fn.iyi
RA=src/compiler/native/regalloc_linear.iyi
PRELUDE=src/iyi/prelude.iyi
mutation 'copy_run: a target seven bytes ahead of its source is written eight at a time' "$PRELUDE" \
  'address &- source.address >= 8_u64 # copy-words-apart' 'address &- source.address >= 7_u64 # copy-words-apart' default,O0 copy_words
mutation 'copy_run: a target behind its source is asked for as one ahead of it' "$PRELUDE" \
  'address &- source.address >= 8_u64 # copy-words-apart' 'source.address &- address >= 8_u64 # copy-words-apart' default,O0 copy_words
mutation 'copy_run: what is left behind the last eight bytes is left out' "$PRELUDE" \
  '        last = count &- 8' $'        last = count &- 8\n        count = count &- (count & 7)' default,O0 copy_words
mutation 'copy_run: the last eight bytes begin inside the run and end behind it' "$PRELUDE" \
  '        last = count &- 8' '        last = count &- 1' default,O0 copy_words
# `simplify` puts a compare's number on the right, so the selector meets one on the left only where no pass ran.
mutation 'isel: a compare with the constant on the left keeps its condition' "$ISEL" \
  '  return cc_g if cc == cc_l' '  return cc_l if cc == cc_l' default,O0 isel_edges
mutation 'isel: an unsigned narrow compare keeps its constant wider than the type' "$ISEL" \
  '        c = c & ((1_i64 << w) - 1_i64)' '        c = c & 4294967295_i64' default isel_edges
mutation 'isel: a multiply by 3 is an lea of the wrong scale' "$ISEL" \
  '      m.size = parts[0] == 3_i64 ? 16 : (parts[0] == 5_i64 ? 32 : 64)' \
  '      m.size = parts[0] == 3_i64 ? 32 : (parts[0] == 5_i64 ? 32 : 64)' default isel_edges
mutation 'isel: every narrow add, subtract and multiply is taken as one that cannot wrap' "$ISEL" \
  '(i.aux_int & 2_i64) != 0_i64 && (t.bits == 8 || t.bits == 16 || t.bits == 32) # nsw-skip-canon' \
  'true && (t.bits == 8 || t.bits == 16 || t.bits == 32) # nsw-skip-canon' default,release narrow_wrap
# The program's class variables start as zero, so an ELF object has them in .bss and the others in .data.
# A variable that starts as zero lies in .bss on Linux and on Windows.
if [ "$HOST_OS" != darwin ]; then
  mutation 'bss: a global after a struct starts inside the padding of the struct' src/compiler/native/driver.iyi \
    '      size = layout.alloc_size(g.value_type) # zero-global-size' '      size = layout.store_size(g.value_type) # zero-global-size' default global_padding
else
  mutation 'data: a global after a struct starts inside the padding of the struct' src/compiler/native/emit.iyi \
    '  w.pad_to(layout.abi_align(g.value_type).to_i64) # global-trailing-padding' '' default global_padding
fi
mutation 'tbss: a thread-local after a struct starts inside the padding of the struct' src/compiler/native/thread_locals.iyi \
  '    size = layout.alloc_size(g.value_type) # tbss-global-size' '    size = layout.store_size(g.value_type)' default global_padding
mutation 'peephole: a test after an add is dropped, though an add leaves the overflow flag set' "$PEEP" \
  '      logical = pop == XOp::And ||' '      logical = pop == XOp::Add || pop == XOp::And ||' release isel_edges
mutation 'peephole: a test after a subtract is dropped' "$PEEP" \
  '      logical = pop == XOp::And ||' '      logical = pop == XOp::Sub || pop == XOp::And ||' release isel_edges
mutation 'peephole: a test is dropped behind a sum though other flags were set since' "$PEEP" \
  'insts[from].asm.nil? && !writes_flags?(amd64_op(insts[from].opcode)) &&' 'insts[from].asm.nil? && amd64_op(insts[from].opcode) != XOp::Test && (writes_of(insts[from]) & bit_of(test.uses[0].reg)) == 0_u64 &&' release flag_tests
mutation 'peephole: a sum answers whether it is less or greater' "$PEEP" \
  'producer.size == test.size && zero_flag_only?(insts, k) # sum-sets-zero' 'producer.size == test.size # sum-sets-zero' release flag_tests isel_edges
mutation 'peephole: a mask that is read again is only a test' "$PEEP" \
  '(after[k] & bit_of(insts[k].defs[0].reg)) == 0_u64 && flags_wanted?(insts, k) # bit-test-dead' 'flags_wanted?(insts, k) # bit-test-dead' release flag_tests
SYSV_REACH=1 mutation 'peephole: a copy is read through its source after a call has clobbered the source' "$PEEP" \
  '      inst.clobbers.each { |r| involved = forget(copy_of, r, involved) }' '      nil' release caller_save isel_edges
mutation 'peephole: a register a copy was made of is not forgotten when it is written, because it is not in the involved set' "$PEEP" \
  '  return involved if (involved & (1_u64 << reg)) == 0_u64 # forget-uninvolved' \
  '  return involved if (involved & (1_u64 << reg)) != 0_u64 # forget-uninvolved' release caller_save isel_edges
mutation 'peephole: a result move is folded into its producer while the producer'"'"'s register is read later' "$PEEP" \
  '          if (live_after[j] & bit_of(a)) == 0_u64' '          if true' release caller_save isel_edges
X86_PRESSURE=1 mutation 'regalloc: the values a call crosses in caller-saved registers are not saved' "$RA" \
  '  scan.insert_call_saves
' '  nil
' release caller_save gc_loop cold_cross
mutation 'isel: the registers an asm writes count as scratch registers for its operands' "$ISEL" \
  'fix_gprs = free_gprs > @desc.regs.scratch_gprs.to_a.count { |r| !taken.includes?(r) } # asm-fixed-when-over-scratch' \
  'fix_gprs = free_gprs > @desc.regs.scratch_gprs.to_a.size # asm-fixed-when-over-scratch' release asm_generated_10
mutation 'isel: a narrow asm input keeps its sign in the bits above it' "$ISEL" \
  '      src = zext(src, arg.type) if arg.type.int? && arg.type.bits > 1 && arg.type.bits < 64 # asm-zero-above' '' default asm_live
# A Windows function keeps its frame record, so rsp is aligned there without the rule.
[ "$HOST_OS" = windows ] || mutation 'isel: an asm with alignstack finds rsp as the function leaves it' "$ISEL" \
  '    keep_frame_record if aux.align_stack' '' default,release asm_live
[ "$HOST_ARCH" != arm64 ] || mutation 'an operand of an asm lives in x16, where the address of a far slot is formed' src/compiler/native/aarch64/isel.iyi \
  'in_x16 = taken.includes?(16) # asm-x16-operand' 'in_x16 = false # asm-x16-operand' default,release asm_live
[ "$HOST_ARCH" != arm64 ] || mutation 'an unsigned constant of an asm is written without the sign its bits have' src/compiler/native/aarch64/isel.iyi \
  '(v.as(Inst).aux_int << above) >> above # asm-signed-constant' 'v.as(Inst).aux_int' default asm_live
X86_PRESSURE=1 NOT_WINDOWS="these programs reach it only with the System V register set" mutation 'regalloc: a spilled float goes into a register an asm names through a scratch register that holds another' "$RA" \
  $'    if copy && inst.fp\n      d = inst.defs[0]' $'    if false\n      d = inst.defs[0]' release asm_live
X86_PRESSURE=1 mutation 'regalloc: a spilled float copied into a register is never read' "$RA" \
  'acc << reload_inst(fn, s.reg, to) # spilled-float-read' 'nil # spilled-float-read' release float_args
mutation 'isel: a parameter read behind the first block is left where it arrives' src/compiler/native/lower.iyi \
  'if arg.is_a?(Param) # read-in-any-block' 'if arg.is_a?(Param) && block == fn.blocks[0] # read-in-any-block' release float_args
mutation 'simplify: a Float32 is compared with a number no Float32 holds' src/compiler/ir/opt/simplify.iyi \
  'wide.to_f32.to_f64 == wide ? @builder.const_float(single, wide) : nil # narrow-compare-exact' \
  '@builder.const_float(single, wide) # narrow-compare-exact' release float_args
X86_PRESSURE=1 mutation 'regalloc: a copy between two spilled values of different slots is dropped' "$RA" \
  'fn.vreg_slot[d.reg] == fn.vreg_slot[s.reg] # copy-same-slot' 'true # copy-same-slot' release spill_rotate coalesce_spill memory_ops
mutation 'isel: a call does not name the registers of its arguments' "$ISEL" \
  '    pending_reg.each { |r| extra << r unless extra.includes?(r) } # call-reads' \
  '    nil # call-reads' release operand_forms
mutation 'isel: a return does not name the registers of its values' "$ISEL" \
  '    returned.each { |reg| r.uses << phys(reg) } # return-reads' \
  '    nil # return-reads' release operand_forms
mutation 'isel: a compare with a constant reads the low byte of an i32' "$ISEL" \
  '      bits = w == 8 || w == 32 ? w : 64 # narrow-compare-width' \
  '      bits = w == 8 || w == 32 ? 8 : 64 # narrow-compare-width' release operand_forms
mutation 'isel: two values extended from different types compare at the width of the first' "$ISEL" \
  '    return 64 unless t == rhs.as(Inst).args[0].type # compare-extended-width' \
  '    nil # compare-extended-width' release operand_forms
mutation 'isel: a bit test asks for the other value of the bit' "$ISEL" \
  '      return ordinal == 0_i64 ? cc_ae : cc_b # bit-test-carry' \
  '      return ordinal == 0_i64 ? cc_b : cc_ae # bit-test-carry' release operand_forms
mutation 'isel: a bit test drops any mask of its count' "$ISEL" \
  'int_const(inner.as(Inst).args[1]) == t.bits.to_i64 - 1_i64 && inner.type.bits >= 32 # bit-test-count' \
  '!int_const(inner.as(Inst).args[1]).nil? && inner.type.bits >= 32 # bit-test-count' release operand_forms
mutation 'encoder: a bit test takes the bit from the count' "$ENCODE" \
  '      put(bt_rr(width(inst), reg(inst.uses[1]), reg(inst.uses[0]))) # bit-test-operands' \
  '      put(bt_rr(width(inst), reg(inst.uses[0]), reg(inst.uses[1]))) # bit-test-operands' release operand_forms
mutation 'isel: a select takes the other value' "$ISEL" \
  '      chosen = cmov_cc(yes[k], no[k], cc)' \
  '      chosen = cmov_cc(no[k], yes[k], cc)' release operand_forms
mutation 'isel: a truncation is taken as in range' "$ISEL" \
  '      bind_result(i, [(i.aux_int & 2_i64) != 0_i64 || not_negative?(i) || low_half_only?(i) ? src : canon(src, t)]) # trunc-in-range' \
  '      bind_result(i, [src]) # trunc-in-range' release operand_forms
mutation 'isel: a zero extension of a value that may be negative keeps its sign' "$ISEL" \
  '    elsif op == Op::ZExt && src_type.bits > 1 && not_negative?(i.args[0])' \
  '    elsif op == Op::ZExt && src_type.bits > 1' release operand_forms
mutation 'isel: a remainder by a divisor over half the range is taken as canonical' "$ISEL" \
  '(remainder ? divisor <= 1_u64.unsafe_shl(bits - 1) : divisor >= 2_u64) # division-canonical' \
  '(remainder ? true : divisor >= 2_u64) # division-canonical' release operand_forms
mutation 'isel: a mask with its sign set is taken to read the low half only' "$ISEL" \
  '      !c.nil? && c.as(Int64) >= 0_i64 && user.args[0] == arg # low-half-mask' \
  '      !c.nil? && user.args[0] == arg # low-half-mask' release operand_forms
mutation 'isel: a test against zero reads the high half of an operand that was not extended' "$ISEL" \
  '        compare_zero(a, bits == 32 && low_half_only?(lhs) ? 32 : 64) # low-half-test' \
  '        compare_zero(a) # low-half-test' release operand_forms
mutation 'isel: a load of an i32 that is read whole is not extended' "$ISEL" \
  '    zero = @zero_loads.has_key?(i) || low_half_only?(i) # low-half-load' \
  '    zero = @zero_loads.has_key?(i) || (i.type.int? && i.type.bits == 32) # low-half-load' release operand_forms
mutation 'isel: a shift of an i32 that is read whole is made on 32 bits' "$ISEL" \
  'constant.as(Int64) < 32_i64 && low_half_only?(i) # low-half-shift' \
  'constant.as(Int64) < 32_i64 && t.bits == 32 # low-half-shift' release operand_forms
mutation 'encoder: a test of 32 bits is made on 64' "$ENCODE" \
  '      put(test_rr(width(inst), reg(inst.uses[1]), reg(inst.uses[0]))) # test-size' \
  '      put(test_rr(64, reg(inst.uses[1]), reg(inst.uses[0]))) # test-size' release operand_forms word_forms
mutation 'encoder: a logical shift right of 32 bits is made on 64' "$ENCODE" \
  '      put(shift_imm(5, width(inst), reg(inst.defs[0]), inst.imm)) # shift-right-width' \
  '      put(shift_imm(5, 64, reg(inst.defs[0]), inst.imm)) # shift-right-width' release low_halves
mutation 'encoder: an arithmetic shift right of 32 bits is made on 64' "$ENCODE" \
  '      put(shift_imm(7, width(inst), reg(inst.defs[0]), inst.imm)) # shift-sign-width' \
  '      put(shift_imm(7, 64, reg(inst.defs[0]), inst.imm)) # shift-sign-width' release low_halves
mutation 'isel: the value of a checked i32 operation is never extended' "$ISEL" \
  '      return true if user.aux_int == 0_i64 && @whole_reads.has_key?(user) # low-half-checked' \
  '      nil # low-half-checked' release operand_forms
mutation 'isel: an i32 result is never extended' "$ISEL" \
  '    t.bits == 32 && !@whole_reads.has_key?(i) ? v : canon(v, t) # low-half-result' \
  '    t.bits == 32 ? v : canon(v, t) # low-half-result' release operand_forms
mutation 'peephole: a load folds into its first reader though it has another' "$PEEP" \
  '          folded = (after[j] & bit_of(r)) == 0_u64 ? memory_form(load, lop, user, uop, r, zero_flag_only?(insts, j)) : nil # memory-operand-dead' \
  '          folded = memory_form(load, lop, user, uop, r, zero_flag_only?(insts, j)) # memory-operand-dead' release operand_forms
mutation 'peephole: a load moves down past a store' "$PEEP" \
  '  when XOp::Mov, XOp::MovF, XOp::MovToF, XOp::MovFromF, XOp::MovImm, XOp::Movsx, XOp::Movzx, XOp::Lea, XOp::LeaIdx, XOp::LeaSym,
       XOp::Add,' \
  '  when XOp::Mov, XOp::MovF, XOp::MovToF, XOp::MovFromF, XOp::MovImm, XOp::Movsx, XOp::Movzx, XOp::Lea, XOp::LeaIdx, XOp::LeaSym,
       XOp::Store, XOp::Add,' release operand_forms
mutation 'peephole: a load moves down past a write of its address' "$PEEP" \
  '        break unless memory_free?(uop, user) && (writes & (bases | bit_of(r))) == 0_u64 # memory-operand-between' \
  '        break unless memory_free?(uop, user) # memory-operand-between' release operand_forms
mutation 'peephole: the sign of a value loaded without one is read from memory' "$PEEP" \
  ' && (load.signed || load.size == 64 || zero_only || user.size == load.size) # memory-test-sign' \
  ' # memory-test-sign' release operand_forms
mutation 'peephole: a 64-bit compare reads its memory at the width of a narrower load' "$PEEP" \
  '    return nil unless !load.fp && user.size == load.size && user.uses.size == 2 && user.uses[0].reg != user.uses[1].reg # memory-compare-width' \
  '    return nil unless !load.fp && user.uses.size == 2 && user.uses[0].reg != user.uses[1].reg # memory-compare-width' release operand_forms
mutation 'encoder: a compare with memory on the left has it on the right' "$ENCODE" \
  '    elsif inst.signed
      put(with_mem(alu(7,' \
  '    elsif false
      put(with_mem(alu(7,' release operand_forms
mutation 'peephole: a sum whose overflow is asked for becomes an address' "$PEEP" \
  ' && !flags_wanted?(insts, k + 1) # sum-flags-unread' \
  ' # sum-flags-unread' release operand_forms
mutation 'peephole: an address is read through parts that have changed' "$PEEP" \
  '      return -1 if changed || through_address(lea, lop, inst).nil? # address-parts-kept' \
  '      return -1 if through_address(lea, lop, inst).nil? # address-parts-kept' release address_forms
mutation 'peephole: an index scaled for one width reads another' "$PEEP" \
  '  m.scale = lea.size // 8 if indexed && user.size != lea.size # address-scale' \
  '  nil # address-scale' release address_forms
mutation 'peephole: an address that is itself stored is not made' "$PEEP" \
  '    return nil unless use.kind == OperandKind::Physical && (use.reg == r) == (n == at) # address-stored' \
  '    return nil unless use.kind == OperandKind::Physical && (use.reg == r || n != at) # address-stored' release address_forms
mutation 'peephole: the marks of the first address folded are lost with the second' "$PEEP" \
  'gone = bool_row(insts.size) if gone.nil?
      last = last_through' \
  'gone = bool_row(insts.size)
      last = last_through' release address_forms
mutation 'peephole: a value updated in memory is not there for its other reader' "$PEEP" \
  '      if (after[k + 2] & bit_of(insts[k].defs[0].reg)) == 0_u64 # memory-update-dead' \
  '      if true # memory-update-dead' release address_forms
mutation 'peephole: a sum for one place in memory is made in another' "$PEEP" \
  '  return nil unless (size == 32 || size == 64) && load.size == size && load.imm == store.imm # memory-update-place' \
  '  return nil unless (size == 32 || size == 64) && load.size == size # memory-update-place' release address_forms
mutation 'peephole: a carry is added without the register its other reader asks for' "$PEEP" \
  '        if (after[k] & bit_of(r)) == 0_u64 && (bit.cond == 2 || !carry_wanted?(insts, k)) # carried-bit-dead' \
  '        if true && (bit.cond == 2 || !carry_wanted?(insts, k)) # carried-bit-dead' release address_forms
mutation 'peephole: the borrow of a sum with a complement is read as its carry' "$PEEP" \
  '(bit.cond == 2 || !carry_wanted?(insts, k)) # carried-bit-dead' \
  'true # carried-bit-dead' release address_forms
mutation 'peephole: the complement of a carry is added as the carry' "$PEEP" \
  '          m.cond = bit.cond # carried-bit-sense' \
  '          m.cond = 2 # carried-bit-sense' release address_forms
mutation 'encoder: an update in memory is always a sum' "$ENCODE" \
  'put(alu_imm_mem(inst.cond, inst.size, mem_base(reg(inst.uses[0])' \
  'put(alu_imm_mem(0, inst.size, mem_base(reg(inst.uses[0])' release address_forms
NOT_WINDOWS="a Windows program reaches a thread-local through its index and %gs" mutation 'encoder: a thread-local is compared at its offset from nothing' "$ENCODE" \
  'mem_abs_sym(1, RelocKind::X86TpOff32, inst.sym, inst.imm)
        else' \
  'mem_abs_sym(0, RelocKind::X86TpOff32, inst.sym, inst.imm)
        else' release gc_loop
mutation 'licm: a load of an array field leaves a loop that may not run, out of a nil check' src/compiler/ir/opt/licm.iyi \
  '      break unless (@writes[loop_id] & blocked) == 0 && (entry_way(loop_id).includes?(at) || (field && entry_touches?(loop_id, inst.args[0].as(Inst))) || object_load?(inst, at, loop_id)) # licm-load-guard' \
  '      break unless (@writes[loop_id] & blocked) == 0 # licm-load-guard' release array_alias

FRAME=src/compiler/native/frame.iyi
# Shrink-wrapping: a callee-saved register is saved in the block that dominates every write of it, once, and restored
# only on the returns that block dominates. Every mutant of a rule makes a callee or a caller lose a register.
mutation 'frame: a save is placed where a return can be reached without it' "$FRAME" \
  '          ok = false unless dominates?(idom, where, r) || !after[r] # shrink-wrap-returns' '          nil # shrink-wrap-returns' default,release shrink_wrap caller_save gc_loop
mutation 'frame: a return that the save does not dominate restores the register' "$FRAME" \
  '  wrap[slot] == 0 || dominates?(idom, wrap[slot], index)' '  true' default,release shrink_wrap caller_save gc_loop
mutation 'frame: the save is placed in the last block that writes the register, not in their common dominator' "$FRAME" \
  $'        where = x\n      end\n    end\n    steps = 0' $'        where = k\n      end\n    end\n    steps = 0' default,release shrink_wrap caller_save gc_loop
mutation 'frame: a wrapped save is never written' "$FRAME" \
  '    block.insts = saves + block.insts unless saves.empty?' '    nil' default,release shrink_wrap caller_save gc_loop

# memory-begin
# A constant-length memset, and a memcpy up to 64 bytes, is stores in line: a chunk that does not cover the tail leaves
# stack bytes behind, and a pattern that is not the byte leaves the wrong ones.
mutation 'isel: an inline fill steps eight bytes past a smaller final chunk, so its tail is never written' "$ISEL" \
  '      off = off + width.to_i64' '      off = off + 8_i64' default,release memory_ops
mutation 'isel: an inline zero fill writes ones' "$ISEL" \
  '        pattern = const_gpr(byte &* 72340172838076673_i64)' '        pattern = const_gpr(1_i64)' default,release memory_ops
# memory-end

# rotate-begin
# Two shifts of one value by amounts that add up to its width are a rotate; any other pair is not.
mutation 'isel: shifts whose amounts do not add up to the width are a rotate' "$ISEL" \
  'k1.as(Int64) + k2.as(Int64) == t.bits.to_i64 # rotate-amounts' \
  'k1.as(Int64) + k2.as(Int64) > 0_i64 # rotate-amounts' release rotates
mutation 'isel: shifts of two different values are a rotate' "$ISEL" \
  'left.args[0] == right.args[0]' \
  'true' release rotates
mutation 'isel: a 32-bit rotate is done in 64 bits' "$ISEL" \
  '    m.size = t.bits == 32 ? 32 : 64' \
  '    m.size = 64' release rotates
# rotate-end

# narrow-begin
# A store of a cut value writes its low bytes only when the cut value has no other reader.
mutation 'isel: a cut value with a second reader is still left out, so the reader sees a register nobody wrote' "$ISEL" \
  '    return unless value.is_a?(Inst) && value.as(Inst).op == Op::Trunc && single_local_use?(value, block)' \
  '    return unless value.is_a?(Inst) && value.as(Inst).op == Op::Trunc' release narrow_store
# narrow-end

# zero-begin
# A load widened without sign is a zero-extending load only when nothing else reads the loaded value, and the load itself keeps
# the sign when the extension is not zero.
mutation 'isel: a loaded value with a second reader is loaded without sign' "$ISEL" \
  '    return unless load.is_a?(Inst) && load.as(Inst).op == Op::Load && load.type.address_space == 0 && single_local_use?(load, block)' \
  '    return unless load.is_a?(Inst) && load.as(Inst).op == Op::Load && load.type.address_space == 0' release zero_load
mutation 'isel: a load asked to zero-extend is made with its sign' "$ISEL" \
  '    m.fp = in_xmm?(lt)
    m.signed = lt.int? && lt.bits > 1 && !zero
    m.imm = frame ? 0_i64 : off' \
  '    m.fp = in_xmm?(lt)
    m.signed = lt.int? && lt.bits > 1
    m.imm = frame ? 0_i64 : off' O0,release zero_load narrow_conv
# zero-end

# canon-begin
# A zero extension of a canonical operand is a positive value of the wider type and a sign extension of one is the same
# register: neither is canonicalised again, and neither is skipped.
mutation 'isel: a zero extension leaves the register as it is' "$ISEL" \
  'bind_result(i, [zext(src, src_type)]) # zext-canonical' \
  'bind_result(i, [src]) # zext-canonical' release,O0 narrow_conv narrow_wrap isel_edges zero_load
mutation 'isel: a sign extension is a zero extension' "$ISEL" \
  'bind_result(i, [signed_value(src, src_type)]) # sext-canonical' \
  'bind_result(i, [zext(src, src_type)]) # sext-canonical' release,O0 narrow_conv narrow_wrap isel_edges
# canon-end

# sym-begin
# A global the program defines is named by its own symbol in the access, rip-relative, with the offset of the leaf as the addend:
# a load of a narrow one keeps its sign, and neither the load nor the store is made at another offset.
mutation 'encode: a load from a global is made eight bytes past it' "$ENCODE" \
  'inst.sym, inst.imm)) # rip-relative-load' \
  'inst.sym, inst.imm + 8_i64)) # rip-relative-load' release globals_addend
mutation 'encode: a store to a global is made eight bytes past it' "$ENCODE" \
  'inst.sym, inst.imm)) # rip-relative-store' \
  'inst.sym, inst.imm + 8_i64)) # rip-relative-store' release globals_addend
mutation 'isel: a narrow signed global is loaded without its sign' "$ISEL" \
  '    m.signed = lt.int? && lt.bits > 1 && !zero
    m.imm = off
    m.sym = sym' \
  '    m.signed = false
    m.imm = off
    m.sym = sym' release globals_addend
# sym-end

# tls-begin
# A thread-local the hosted front end names by the thread pointer and its offset is read and written in the access itself, %fs
# and the offset, and the sum is made again for each access.
NOT_WINDOWS="a Windows program reaches a thread-local through its index and %gs" mutation 'encode: a thread-local load folded into %fs is made through %gs' "$ENCODE" \
  'mem_abs_sym(1, RelocKind::X86TpOff32, inst.sym, inst.imm)) # tpoff-load' \
  'mem_abs_sym(2, RelocKind::X86TpOff32, inst.sym, inst.imm)) # tpoff-load' default,release tls_fold
# A fiber that parks or is preempted may go on on another thread: the thread pointer is read in the access, not once in the function.
NOT_WINDOWS="a Windows program reaches a thread-local through its index and %gs" mutation 'isel: a thread-local is read through the thread pointer the function was entered with' "$ISEL" \
  '  def load_leaf_tls(sym : Int32, off : Int64, lt : IrType, zero : Bool = false) : Int32
' \
  '  def load_leaf_tls(sym : Int32, off : Int64, lt : IrType, zero : Bool = false) : Int32
    entered = gpr
    first = xop(XOp::LoadTp)
    first.defs << vop(entered)
    @mf.blocks[0].insts.insert(0, first)
    address = xop(XOp::LeaTpOff)
    address.sym = sym
    address.defs << vop(gpr)
    address.uses << vop(entered)
    emit(address)
    return load_leaf(address.defs[0], off, lt, zero) if sym >= 0
' release tls_migrate
# tls-end

# framealu-begin
# A spilled value that is the second operand of an add, subtract, and, or, xor or compare is read by the instruction from its
# slot, when nothing reads the register it passed through; the digit is the operation's own.
X86_PRESSURE=1 mutation 'peephole: a slot read by a subtract is read by an add' src/compiler/native/amd64/opcodes.iyi \
  '  when XOp::Sub then 5
  when XOp::Xor then 6' \
  '  when XOp::Sub then 0
  when XOp::Xor then 6' release pressure_frame
X86_PRESSURE=1 mutation 'peephole: a slot is read by the operation though its register is read after' "$PEEP" \
  ' && (live_after[k + 1] & bit_of(r)) == 0_u64 && register_alu_digit(sop) >= 0' \
  ' && register_alu_digit(sop) >= 0' release pressure_frame
# framealu-end

# idiom-begin
# A loop that copies or fills one element at a time is a call of memcpy or memset for a run of enough bytes (min_bytes): the
# size of the call is the count of elements times their size, and a fill's byte is the one the word repeats.
mutation 'idiom: the size of a copy of words is the count of them, in bytes' src/compiler/ir/opt/idiom.iyi \
  '    bytes = size == 1_i64 ? count : @builder.mul(count, @builder.const_int(i64, size))' \
  '    bytes = count' release idiom_loops idiom_overlap
mutation 'idiom: a copy whose destination lies inside the source is made by the call' src/compiler/ir/opt/idiom.iyi \
  '@builder.icmp(IntPredicate::ULE, @builder.sub(gap, bytes), room) # idiom-apart' \
  '@builder.icmp(IntPredicate::NE, gap, @builder.const_int(i64, 0_i64)) # idiom-apart' release idiom_overlap
# A copy of narrow elements between addresses of no word moves words from the start and the last eight bytes from the end.
mutation 'idiom: an unaligned copy is one word and the last one' src/compiler/ir/opt/idiom.iyi \
  '@builder.icmp(IntPredicate::ULT, following, last), words, tail) # idiom-words-left' \
  '@builder.icmp(IntPredicate::UGT, following, last), words, tail) # idiom-words-left' release idiom_overlap
mutation 'idiom: an unaligned copy leaves out its last bytes' src/compiler/ir/opt/idiom.iyi \
  '    copy_piece(tail, dest, source, last, size) # idiom-tail' \
  '    nil # idiom-tail' release idiom_overlap
# References are copied with the collector's barrier, which keeps their loop a loop: a round of gc_idiom that lost the barrier
# loses the payload it moved under a mark.
NOT_WINDOWS="the mark has reached the payloads before the mutant moves them there (0 of 400 rounds)" mutation 'barrier: every barrier is taken for one of a stack address, so a copied reference is not shaded' src/compiler/ir/opt/barrier.iyi \
  '    return stack if stack_only # mutation S9B2: early pass must not remove a heap barrier' \
  '    return true if stack_only # mutation S9B2: early pass must not remove a heap barrier' release gc_idiom
# idiom-end

# imm-begin
# A checked add, subtract or multiply with a constant operand is the instruction's immediate: the flag it leaves is the
# width's own, the constant of a subtract is never moved to the other side, and one that does not fit 32 bits is in a register.
mutation 'isel: a 32-bit checked operation with an immediate is done in 64 bits, so its overflow is not seen' "$ISEL" \
  'tied_imm(imm_kind, a, immediate.as(Int64), 32)' \
  'tied_imm(imm_kind, a, immediate.as(Int64), 64)' default,release imm_add32 imm_sub32 imm_mul32 imm_uadd32 imm_usub32
mutation 'isel: the constant on the left of a checked subtract is taken as the right operand' "$ISEL" \
  '      if constant.nil? && !form.sub' \
  '      if constant.nil?' default,release imm_sub32 imm_sub64
mutation 'isel: a constant that does not fit 32 bits is cut to its low half as the immediate of a checked operation' "$ISEL" \
  '      immediate = constant if fits
' \
  '      immediate = (constant.as(Int64) << 32) >> 32 if !constant.nil?
' default,release imm_add64
mutation 'isel: the operands of a commutative checked operation are exchanged when its left constant does not fit an immediate' "$ISEL" \
  'source = i.args[1] if swapped && fits # overflow-swap' \
  'source = i.args[1] if swapped # overflow-swap' default,release imm_add64
# imm-end

# addr-begin
# An address of integer arithmetic or a field of an object is named by its base, scaled index and displacement in the access
# itself: the scale is the shift's, the displacement is the constant's, and a value that is more than the address of
# accesses is a value of its own.
mutation 'isel: the index of an integer address is scaled by two whatever the shift' "$ISEL" \
  'return {v.as(Inst).args[0], 1 << k.as(Int64).to_i32} # int-scale' \
  'return {v.as(Inst).args[0], 2} # int-scale' default,release addr_fold
mutation 'isel: the constant added to an integer address is not part of it' "$ISEL" \
  'return IntAddress.new(other, nil, 1, c) # int-disp' \
  'return IntAddress.new(other, nil, 1, 0_i64) # int-disp' default,release addr_fold
mutation 'isel: every value is taken to be only the address of accesses' "$ISEL" \
  '(@uses[v]? || 0) == (@mem_uses[v]? || 0) # access-only' \
  'true # access-only' default,release addr_fold
# addr-end

# store-begin
# A store of a constant is the instruction's own immediate, at its own width; a float stored at an index is stored from its
# xmm register.
mutation 'isel: the displacement and the value of a store immediate are exchanged' "$ISEL" \
  'store_imm_operand(disp, immediate.as(Int64)) # store-imm-pack' \
  'store_imm_operand(immediate.as(Int64), disp) # store-imm-pack' default,release store_imm
mutation 'isel: a null pointer is stored as one' "$ISEL" \
  'return 0_i64 if value.is_a?(Inst) && value.as(Inst).op == Op::ConstNull' \
  'return 1_i64 if value.is_a?(Inst) && value.as(Inst).op == Op::ConstNull' default,release store_imm
mutation 'encode: a store immediate is always 64 bits wide' "$ENCODE" \
  'mov_imm(inst.size, 0, store_imm_value' \
  'mov_imm(64, 0, store_imm_value' default,release store_imm
mutation 'isel: an indexed float store is written as an integer store' "$ISEL" \
  'm.fp = true # store-idx-fp' \
  'm.fp = false # store-idx-fp' default,release addr_fold
# Each selector has the conversion of its own: this host's is the one broken.
mutation 'the sign of a 128-bit integer is lost on its way to a float' "src/compiler/native/$([ "$HOST_ARCH" = arm64 ] && echo aarch64 || echo amd64)/isel.iyi" \
  '    name = signed ? "__iyi_native_floattidf" : "__iyi_native_floatuntidf"' \
  '    name = "__iyi_native_floatuntidf"' \
  default wide_float
[ "$HOST_ARCH" != arm64 ] || mutation 'fma: the sum is subtracted' src/compiler/native/aarch64/encode.iyi \
  '0x1F000000_i64, 0x1F400000_i64' \
  '0x1F008000_i64, 0x1F408000_i64' \
  default fma
# store-end

# frame-begin
# A value spilled to a slot is updated and compared in the slot itself, by the operation's own digit, and only when nothing reads
# the register it passed through.
X86_PRESSURE=1 mutation 'peephole: a slot updated in place by an add is updated by a subtract' src/compiler/native/amd64/opcodes.iyi \
  'when XOp::AddImm then 0 # frame-add-digit' \
  'when XOp::AddImm then 5 # frame-add-digit' default,release coalesce_spill addr_fold
X86_PRESSURE=1 mutation 'peephole: a slot compared with a constant is subtracted from' "$PEEP" \
  'm.cond = 7           # frame-cmp-digit' \
  'm.cond = 5           # frame-cmp-digit' O0,release coalesce_spill addr_fold
X86_PRESSURE=1 NOT_WINDOWS="these programs reach it only with the System V register set" mutation 'peephole: a slot is updated in place though its register is read after' "$PEEP" \
  '  return nil if n < 0 || (live_after[n] & bit_of(r)) != 0_u64 # frame-rmw-dead' \
  '  return nil if n < 0 # frame-rmw-dead' default,release coalesce_spill addr_fold
X86_PRESSURE=1 mutation 'encoder: a slot updated by a register is compared with it' "$ENCODE" \
  'put(with_mem(alu(inst.cond, 64, reg(inst.uses[0]), 0), slot_mem(inst.uses[1])))' \
  'put(with_mem(alu(7, 64, reg(inst.uses[0]), 0), slot_mem(inst.uses[1])))' default,release coalesce_spill addr_fold address_forms pressure_frame
X86_PRESSURE=1 mutation 'peephole: a result goes to its place over a value read before the move' "$PEEP" \
  '  touch < 0 || touch >= j # result-move-between' \
  '  true # result-move-between' default,release coalesce_spill addr_fold address_forms pressure_frame
# frame-end

# An address made from a buffer's end, or off a pointer ahead of its start, with nothing else to hold the buffer over a collection.
# Whether a buffer is lost depends on the words a stack happens to keep, and on arm64 it hardly ever is: there the shape of the
# code proves the rule (native_isel_fold_exercise), here the programs do.
X86_LOSES=1
mutation 'effects: an address at a distance is taken to lie in its base' src/compiler/ir/opt/effects.iyi \
  '  return false if int_value(first) == 0_i64                                # held-first' \
  '  return false if !int_value(first).nil?                                   # held-first' release held_ahead held_kinds
HELD=src/compiler/native/held_addresses.iyi
mutation 'isel: a call between an address and its load is not seen' "$HELD" \
  '      @stretch = @stretch + 1 # held-call' \
  '      nil # held-call' release held_ahead held_store
mutation 'isel: a call in a block between an address and its load is not seen' "$HELD" \
  '        return true if looked > WALK || last != @firsts[k] # held-way' \
  '        return true if looked > WALK # held-way' release held_ways
mutation 'isel: a call behind an address in its own block is not seen from another' "$HELD" \
  '          return true if from != last # held-address-block' \
  '          nil # held-address-block' release held_ways
mutation 'isel: a call ahead of a load in its block is not seen from the address' "$HELD" \
  '    return true if stretch != @firsts[block.number] # held-access-block' \
  '    nil # held-access-block' release held_ways
X86_LOSES=0
mutation 'isel: an address that leaves its base is named by its parts' "$ISEL" \
  '    return if @held.held?(gep) # held-address' \
  '    nil # held-address' release held_ahead
mutation 'isel: an address made of a number is named by the number of its base' "$ISEL" \
  '    held = @held.held?(p) || @held.made_ahead?(p, p.args[0])' \
  '    held = false' release held_numbers held_steps
mutation 'peephole: an address is folded back into its loads behind a call' "$PEEP" \
  '    return -1 if inst.call                               # address-over-call' \
  '    nil                                                  # address-over-call' release held_kinds

# Words read in part, joined and put together again.
# Where a pass runs, the product is gone ahead of the back end: -O0 and --debug builds keep it.
mutation 'isel: a wrapped product times one keeps the high half of its register' "$ISEL" \
  '      bind_result(i, [fits ? a : canon_result(i, a, t)]) # multiply-by-one' \
  '      bind_result(i, [a]) # multiply-by-one' O0 word_forms
mutation 'isel: a truncation that keeps its operand is taken to read the low half only' "$ISEL" \
  '      (user.aux_int & 2_i64) == 0_i64 && !not_negative?(user) # low-half-cut' \
  '      true # low-half-cut' release word_forms
mutation 'isel: a chain of i32 results is extended at its end alone' "$ISEL" \
  '        @whole_reads.count(arg) # low-half-passed' \
  '        nil # low-half-passed' release word_forms
mutation 'isel: a sum that is not extended itself is taken to settle its operands' "$ISEL" \
  '    (i.aux_int & 2_i64) == 0_i64 && !not_negative?(i) # low-half-extends' \
  '    true # low-half-extends' release word_forms
mutation 'isel: an address behind a checked difference is ahead of it' "$ISEL" \
  '    {pair.as(Inst).args[0], form.sub ? 0_i64 - by.as(Int64) : by.as(Int64)} # checked-offset' \
  '    {pair.as(Inst).args[0], by.as(Int64)} # checked-offset' release word_forms
mutation 'isel: a checked sum whose value nothing reads wraps one number early' "$ISEL" \
  '      compare_const(a, form.sub ? immediate.as(Int64) : 0_i64 - immediate.as(Int64)) # checked-flag-alone' \
  '      compare_const(a, form.sub ? immediate.as(Int64) : 1_i64 - immediate.as(Int64)) # checked-flag-alone' release word_forms
mutation 'fold: a sign extension to 128 bits is taken to have an empty high word' src/compiler/ir/opt/fold.iyi \
  '  return source.args[0].type.int? && source.args[0].type.bits <= 64 if source.op == Op::ZExt # wide-high-zero' \
  '  return source.args[0].type.int? && source.args[0].type.bits <= 64 if (source.op == Op::ZExt || source.op == Op::SExt) # wide-high-zero' release word_forms
mutation 'isel: a 128-bit shift by over 64 is one short' "$ISEL" \
  '      return [const_gpr(0_i64), by == 64_i64 ? a[0] : tied_imm(XOp::ShlImm, a[0], by - 64_i64)] if by >= 64_i64 # wide-shift-word' \
  '      return [const_gpr(0_i64), by == 64_i64 ? a[0] : tied_imm(XOp::ShlImm, a[0], by - 63_i64)] if by >= 64_i64 # wide-shift-word' release word_forms
mutation 'simplify: the halves of two other sums are taken for a carry' src/compiler/ir/opt/simplify.iyi \
  '    return nil unless (p == a && q == b) || (p == b && q == a) # carry-of-the-same-two' \
  '    return nil if p.nil? || q.nil? # carry-of-the-same-two' release carry_words
mutation 'simplify: a high half a place short is taken for one of a carry' src/compiler/ir/opt/simplify.iyi \
  '    by.as(Inst).aux_int == 64_i64 && by.as(Inst).aux_hi == 0_i64 ? shift.args[0] : nil # carry-shift-64' \
  '    by.as(Inst).aux_int >= 63_i64 && by.as(Inst).aux_hi == 0_i64 ? shift.args[0] : nil # carry-shift-64' release carry_words
mutation 'fold: a shift by 63 is taken to empty the high word' src/compiler/ir/opt/fold.iyi \
  '    return by.as(Inst).aux_int >= 64_i64 && by.as(Inst).aux_int < 128_i64 # wide-high-shift' \
  '    return by.as(Inst).aux_int >= 63_i64 && by.as(Inst).aux_int < 128_i64 # wide-high-shift' release carry_words
mutation 'isel: any compare after a 128-bit add is answered with its carry' "$ISEL" \
  '      if test.op == Op::ICmp && test.aux_int == IntPredicate::ULT.value.to_i64 && test.args[0] == sum && (test.args[1] == sum.args[0] || test.args[1] == sum.args[1]) && !@deferred.has_key?(test) # wide-carry-flag' \
  '      if test.op == Op::ICmp && test.aux_int == IntPredicate::ULT.value.to_i64 && test.args[0] == sum && !@deferred.has_key?(test) # wide-carry-flag' release carry_words
mutation 'isel: whether a 128-bit add did not wrap is answered with its carry' "$ISEL" \
  '      if test.op == Op::ICmp && test.aux_int == IntPredicate::ULT.value.to_i64 && test.args[0] == sum && (test.args[1] == sum.args[0] || test.args[1] == sum.args[1]) && !@deferred.has_key?(test) # wide-carry-flag' \
  '      if test.op == Op::ICmp && (test.aux_int == IntPredicate::ULT.value.to_i64 || test.aux_int == IntPredicate::UGE.value.to_i64) && test.args[0] == sum && (test.args[1] == sum.args[0] || test.args[1] == sum.args[1]) && !@deferred.has_key?(test) # wide-carry-flag' release carry_words
mutation 'simplify: a difference with the number on its left is turned round' src/compiler/ir/opt/simplify.iyi \
  '      value = number_last(inst) if !value && (inst.op == Op::Add || inst.op == Op::Mul || inst.op == Op::And || inst.op == Op::Or || inst.op == Op::Xor)' \
  '      value = number_last(inst) if !value && (inst.op == Op::Add || inst.op == Op::Sub || inst.op == Op::Mul || inst.op == Op::And || inst.op == Op::Or || inst.op == Op::Xor)' release turned_numbers
mutation 'peephole: the low half of a value that is still read is taken as its low byte' "$PEEP" \
  '            m.imm = sum.imm == 255_i64 ? 8_i64 : 16_i64' \
  '            m.imm = 8_i64' release masked_copies
mutation 'peephole: a compare is dropped where two ways meet' "$PEEP" \
  '      from[s] = from[s] == -1 ? b : -2 if s >= 0 && s < n' \
  '      from[s] = b if s >= 0 && s < n' release word_forms
mutation 'chains: a carry word read for itself too is taken from the flag alone' "$PEEP" \
  'while !chains.has_key?(v) && @reads[v] == 1 && copied_from(v) >= 0' \
  'while !chains.has_key?(v) && copied_from(v) >= 0' release limb_chains
mutation 'chains: a word that wraps is taken from the flag' "$ISEL" \
  'm.signed = wide_terms(i, 3) <= 6 # carry-cannot-wrap' \
  'm.signed = wide_terms(i, 3) <= 12 # carry-cannot-wrap' release limb_chains
mutation 'chains: a copy of a limb stays where the limb is not made yet' "$PEEP" \
  'if inst.uses.any? { |op| op.kind == OperandKind::Virtual && made.includes?(op.reg) }' \
  'if inst.uses.any? { |op| false }' release limb_chains
mutation 'peephole: a flag asked again is asked the other way round' "$PEEP" \
  'insts[j].cond = insts[j].cond == 5 ? cc : cc_invert(cc) # flag-test-condition' \
  'insts[j].cond = insts[j].cond == 4 ? cc : cc_invert(cc) # flag-test-condition' release limb_chains
mutation 'peephole: a flag turned round is left as it was' "$PEEP" \
  'flag.cond = cc_invert(flag.cond) if op == XOp::XorImm' \
  'nil if op == XOp::XorImm' release limb_chains
mutation 'peephole: a product with a factor in memory is encoded as a sum' "$PEEP" \
  'digit = uop == XOp::Imul ? memory_imul : register_alu_digit(uop)' \
  'digit = uop == XOp::Imul ? 0 : register_alu_digit(uop)' release limb_chains
mutation 'peephole: a factor in memory is read from the start of its record' "$PEEP" \
  'm.imm = load.imm # memory-factor-place' 'm.imm = 0_i64 # memory-factor-place' release limb_chains
X86_PRESSURE=1 mutation 'regalloc: an argument is read again where a tail call has written' "$RA" \
  'return nil if !arrival_load?(fn.isa, inst) && names_frame_pointer?(fn.isa, inst) # arrival-area-written' \
  'nil # arrival-area-written' release limb_chains
X86_PRESSURE=1 mutation 'regalloc: an argument a loop writes is read where it arrived' "$RA" \
  'next unless writes[v] == 1 && !fn.vreg_wide[v] # arrival-written-once' \
  'next unless !fn.vreg_wide[v] # arrival-written-once' release limb_chains
mutation 'idiom: a choice by bits is made with the wrong word' src/compiler/ir/opt/idiom.iyi \
  '      return {mask, set.args[1 - s], clear.args[1 - c]} if set.args[s] == mask # choose-same-mask' \
  '      return {mask, set.args[1 - s], clear.args[c]} if set.args[s] == mask # choose-same-mask' release word_forms
mutation 'sink: the flag of a checked sum is asked one number off' src/compiler/ir/opt/sink.iyi \
  '      left = Builder.new(@mod).const_int(type, -1_i64 - by.as(Int64)) # ask-what-is-left' \
  '      left = Builder.new(@mod).const_int(type, 0_i64 - by.as(Int64)) # ask-what-is-left' release raise_ways
mutation 'bytes: bytes read from places that are not in a row are one word' src/compiler/ir/opt/bytes.iyi \
  '      return nil unless here.base == first.as(Spot).base && here.index == first.as(Spot).index && here.offset == first.as(Spot).offset &+ step &* k.to_i64 # bytes-in-a-row' \
  '      return nil unless here.base == first.as(Spot).base && here.index == first.as(Spot).index # bytes-in-a-row' release word_forms
mutation 'bytes: bytes read with a write between them are one word' src/compiler/ir/opt/bytes.iyi \
  '      return nil if writes_memory?(inst) || opaque?(inst) # bytes-unwritten' \
  '      nil # bytes-unwritten' release word_forms
mutation 'bytes: bytes stored at places that are not in a row are one word' src/compiler/ir/opt/bytes.iyi \
  '        break unless here.base == spot.base && here.index == spot.index && here.offset == spot.offset &+ found.size.to_i64 # stored-in-a-row' \
  '        break unless here.base == spot.base && here.index == spot.index # stored-in-a-row' release word_forms
mutation 'bytes: bytes stored out of their order are one word' src/compiler/ir/opt/bytes.iyi \
  '        break unless byte.from == word && byte.place == (big ? one.place - found.size : found.size)                        # stored-byte-next' \
  '        break unless byte.from == word # stored-byte-next' release word_forms
mutation 'bytes: bytes stored with a read between them are one word' src/compiler/ir/opt/bytes.iyi \
  '      elsif !pure?(inst) # stored-unread' \
  '      elsif false # stored-unread' release word_forms
mutation 'bytes: a word stored the highest byte first is not turned round' src/compiler/ir/opt/bytes.iyi \
  '    value = put(swap(value)) if big # stored-turned' \
  '    nil # stored-turned' release word_forms
mutation 'bytes: a word turned round is one byte off' src/compiler/ir/opt/bytes.iyi \
  '    result = put(new_inst(Op::LShr, wide, [result, number(wide, off)] of Value)) if off > 0    # bytes-low' \
  '    result = put(new_inst(Op::LShr, wide, [result, number(wide, off - 8)] of Value)) if off > 0    # bytes-low' release word_forms
mutation 'copies: a struct written since it was read is copied' src/compiler/ir/opt/copies.iyi \
  '    return nil if writes_memory?(inst) || opaque?(inst) # copy-unwritten' \
  '    nil # copy-unwritten' release word_forms
mutation 'rejoin: a field written since is taken to be what was read' src/compiler/ir/opt/rejoin.iyi \
  '        return nil if writes_memory?(inst) || opaque?(inst) # rejoin-written-since' \
  '        nil # rejoin-written-since' release word_forms
# spill-begin
# The values of a function that has more of them than registers are copied between slots and registers; a copy of a value that
# lives on beside its source, or one changed while the other lives, keeps its own register.
X86_PRESSURE=1 mutation 'regalloc: a copy whose destination is redefined while its source lives is merged' "$RA" \
  'conflict[d_k] = true if d_k >= 0 && !own && bit?(live, cand_src[d_k])' \
  'conflict[d_k] = true if false' default,release coalesce_spill
X86_PRESSURE=1 mutation 'regalloc: a copy whose source is redefined while its destination lives is merged' "$RA" \
  's_k = src_head[op.reg]
        while s_k >= 0
          conflict[s_k] = true if bit?(live, cand_dst[s_k])' \
  's_k = -1
        while s_k >= 0
          conflict[s_k] = true if bit?(live, cand_dst[s_k])' default,release coalesce_spill
X86_PRESSURE=1 mutation 'regalloc: a reload of a spilled copy goes to the wrong register' "$RA" \
  'acc << reload_inst(fn, s.reg, fn.vreg_home[d.reg])' \
  'acc << reload_inst(fn, s.reg, fn.vreg_home[d.reg] == 0 ? 1 : 0)' default,release coalesce_spill
mutation 'regalloc: a store to a spill slot is dropped though the slot is read between the two' "$RA" \
  'pending[slot] = -1 if slot >= 0 && slot <= top' \
  'nil' default,release coalesce_spill
# spill-end
X86_PRESSURE=1 mutation 'regalloc: how often a block runs is not held to a number that can be added up' "$RA" \
  '      while d > 0 && factor < most_frequent # deep-loops-saturate' '      while d > 0 && factor < limit # deep-loops-saturate' release deep_loops

# A splat that counts is made of the two halves of the steps: each selector's own is broken.
mutation 'isel: the halves of a splat that counts change places' "$ISEL" \
  'made = packed(0x6C_i64, halves[0], halves[1]) # packed-counting-halves' \
  'made = packed(0x6C_i64, halves[1], halves[0]) # packed-counting-halves' release byte_fill
[ "$HOST_ARCH" != arm64 ] || mutation 'isel: the halves of a splat that counts change places on arm64' src/compiler/native/aarch64/isel.iyi \
  'made = packed(0x4EC03800_i64, low, high) # packed-counting-halves' \
  'made = packed(0x4EC03800_i64, high, low) # packed-counting-halves' release byte_fill

mutation 'isel: a remainder taken from a divide before it is its quotient' "$ISEL" \
  'result = op == Op::SDiv || op == Op::UDiv ? parts[0] : parts[1] # quotient-or-remainder' \
  'result = !first.nil? || op == Op::SDiv || op == Op::UDiv ? parts[0] : parts[1] # quotient-or-remainder' release paired_divides
[ "$HOST_ARCH" = arm64 ] || mutation 'isel: the upper lane of a register of two is not brought down' src/compiler/native/amd64/isel.iyi \
  'if i.aux_int == 1_i64 # lane-upper' 'if i.aux_int == 2_i64 # lane-upper' release pairs

mutation 'peephole: a loop test whose other way does not follow is left to fall through' "$PEEP" \
  'return if follows && other == after # loop-test-falls' 'return if follows # loop-test-falls' release loop_shapes

# The same for what no output shows: build the mutant tool and ask loop_shapes for its loops.
mutant_heads() {
  build_tool "$WORK/mutant" || { tail -n 20 "$WORK/build.log"; return 2; }
  loop_heads "$WORK/mutant$EXE"
}
if [ "$HOST_ID" = linux-x86_64 ]; then
  MUTATIONS_RUN=$((MUTATIONS_RUN + 2))
  prove_mutation 'encoder: a loop head is not aligned' "$REPO/$ENCODE" \
    '    put_nops(enc.bytes, ((16_i64 - (enc.here & 15_i64)) & 15_i64).to_i32) if heads[at] # loop-head-aligned
' '' -- mutant_heads || fail 'encoder: a loop head is not aligned was not caught'
  prove_mutation 'peephole: a loop test of two parts is copied one part' "$REPO/$PEEP" \
    'LOOP_TEST_PARTS = 2 # loop-test-parts' 'LOOP_TEST_PARTS = 1 # loop-test-parts' -- mutant_heads || fail 'peephole: a loop test of two parts was not caught'
fi

echo "mutations run: $MUTATIONS_RUN ($HOST_ID)"
if [ "$failures" -eq 0 ]; then
  echo 'ALL NATIVE RELEASE DIFFERENTIAL CHECKS PASSED'
  exit 0
fi
echo 'SOME NATIVE RELEASE DIFFERENTIAL CHECKS FAILED'
exit 1

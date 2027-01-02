#!/usr/bin/env bash
# Compare lexical closure facts with the hosted compiler on the same fixture prelude.
# Floors only rise once proven on a green head. The semclos_local WIP-only 4
# counted an external lib fun, which has no body or lexical frame; corrected to 3.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
cd "$REPO" || exit 1
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT INT TERM
REPO_NATIVE="$(native_path "$REPO")"
WORK_NATIVE="$(native_path "$WORK")"
. "$REPO/bench/lib/mutation.sh"
if [ "$HOST_OS" = windows ]; then
  PRELUDE_PATH="$REPO_NATIVE/bench/fixtures/semclos_prelude;$REPO_NATIVE/src"
else
  PRELUDE_PATH="$REPO_NATIVE/bench/fixtures/semclos_prelude:$REPO_NATIVE/src"
fi
export CRYSTAL_PATH="$REPO_NATIVE/src" IYI_CONFIG_PATH="$REPO_NATIVE/src" IYI_PATH="$REPO_NATIVE/src"
HOSTED_COMPILER="$REPO/bench/lib/hosted"
HOST_LLVM_CONFIG="${LLVM_CONFIG:-$(command -v llvm-config || true)}"
ORACLE="$WORK/oracle$EXE"
PORT="$WORK/port$EXE"
FLOOR="$REPO/bench/selfhost_closures.floor"

printf '%s\n' '== 1. Building the oracle and closure facts driver'
if ! LLVM_CONFIG="$HOST_LLVM_CONFIG" "$HOSTED_COMPILER" build -Di_know_what_im_doing -o "$WORK_NATIVE/oracle$EXE" "$REPO_NATIVE/bench/selfhost_closure_oracle.cr" > "$WORK/oracle.log" 2>&1; then
  awk 'NR<=30' "$WORK/oracle.log"
  exit 1
fi
build_port() {
  rm -f "$PORT"
  "$REPO/bench/lib/hosted" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/bench/selfhost_closures_exercise.iyi" > "$WORK/port.log" 2>&1 && [ -x "$PORT" ] || { awk 'NR<=30' "$WORK/port.log"; return 1; }
}
build_port || exit 1
if ! "$PORT" > "$WORK/self-check.log" 2>&1; then
  awk 'NR<=30' "$WORK/self-check.log"
  exit 1
fi

compare_fixtures() {
  local fixture rel expected count
  for fixture in bench/fixtures/semclos_*.iyi; do
    rel="$fixture"
    IYI_PATH="$PRELUDE_PATH" "$ORACLE" "$fixture" > "$WORK/oracle.out" 2> "$WORK/oracle.err" || { awk 'NR<=10' "$WORK/oracle.err"; return 2; }
    "$PORT" "$fixture" > "$WORK/port.out" 2> "$WORK/port.err" || { awk 'NR<=10' "$WORK/port.err"; return 2; }
    if ! diff -u "$WORK/oracle.out" "$WORK/port.out"; then
      printf 'DIFFERENT: %s\n' "$rel"
      return 1
    fi
    count=$(awk 'END {print NR+0}' "$WORK/oracle.out")
    expected=$(awk -v name="$rel" '$1 == name { print $2 }' "$FLOOR")
    if [ -z "$expected" ] || [ "$count" != "$expected" ] || [ "$count" -eq 0 ]; then
      printf 'FLOOR MISMATCH: %s %s expected %s\n' "$rel" "$count" "${expected:-missing}"
      return 1
    fi
    printf '  %s: %s identical frames\n' "$rel" "$count"
  done
}

printf '%s\n' '== 2. Comparing closure facts'
compare_fixtures || exit 1
refusal_check() {
  "$PORT" --refusals bench/fixtures/semclos_literal_changing.iyi > "$WORK/refusals.out" 2>&1 || return 2
  awk '/^refusal: closured variable value assigned values of more than one type$/ { found=1 } END { exit !found }' "$WORK/refusals.out"
}
if ! refusal_check; then
  printf '%s\n' 'MISSING REFUSAL: changing captured variable type'
  exit 1
fi
# LocalFlow, the check of the locals' types before the lowering: what it says of each read when the read has a type too narrow.
LOCAL_FLOW_READS="$REPO/bench/fixtures/local_flow_reads"
local_flow_check() {
  "$PORT" --local-flow bench/fixtures/local_flow_reads.iyi > "$WORK/local_flow.out" 2> "$WORK/local_flow.err" || { awk 'NR<=10' "$WORK/local_flow.err"; return 2; }
  tr -d '\r' < "$LOCAL_FLOW_READS.txt" > "$WORK/local_flow.expected"
  diff -u "$WORK/local_flow.expected" "$WORK/local_flow.out"
}
if ! local_flow_check; then
  printf '%s\n' 'DIFFERENT: what LocalFlow says of the reads'
  exit 1
fi
printf '  local flow: %s reads judged\n' "$(awk '/^[0-9]/ { n++ } END { print n + 0 }' "$WORK/local_flow.out")"
# A frame's facts cost its own bindings. ClosureFrame#finish once listed every name visible from the frame, kept
# unique with Array#includes?, so each block and proc frame paid the square of the program frame's names; the
# definition probes bind a program local per definition, and std_http's stage-one build spent over 300 s there
# (closures af6d7f806). The check is a ratio, so it holds on fast and slow hosts alike: with the same 300 blocks,
# four times the program's locals must take under SCALE_RATIO times as long. The driver's own work grows with the
# locals, so the fixed analysis gives about 4; the quadratic finish gave about 13 to 15 at these sizes, and its
# larger run is stopped at the bound rather than waited for.
SCALE_SMALL=2000
SCALE_LARGE=8000
SCALE_RATIO=8
for locals in "$SCALE_SMALL" "$SCALE_LARGE"; do
  awk -v locals="$locals" 'BEGIN {
    print "def run_block\n  yield 1\nend"
    for (i = 0; i < locals; i++) print "v" i " = " i
    for (i = 0; i < 300; i++) print "run_block { |b" i "| b" i " }"
  }' > "$WORK/scale$locals.iyi"
done
# scale_time LOCALS DEADLINE: the driver's seconds on the program of LOCALS locals; `timeout` past DEADLINE seconds,
# `fail` when the driver fails.
scale_time() {
  "$PY" - "$(native_path "$PORT")" "$WORK_NATIVE/scale$1.iyi" "$2" "$WORK_NATIVE/scale.out" <<'PY'
import subprocess
import sys
import time

executable, program, deadline, log = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
with open(log, 'wb') as out:
    started = time.monotonic()
    child = subprocess.Popen([executable, program], stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT)
    try:
        rc = child.wait(timeout=deadline)
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait()
        print('timeout')
        sys.exit(0)
    print('%.2f' % (time.monotonic() - started) if rc == 0 else 'fail')
PY
}
# scale_check: 1 when the larger program takes SCALE_RATIO times the smaller one's time or more, 2 when the driver
# fails on either.
scale_check() {
  local small large limit
  small="$(scale_time "$SCALE_SMALL" 900)"
  case "$small" in
    timeout|fail|'') echo "  $SCALE_SMALL locals: $small"; awk 'NR<=10' "$WORK/scale.out"; return 2 ;;
  esac
  limit="$(awk -v s="$small" -v r="$SCALE_RATIO" 'BEGIN { printf "%.2f", s * r }')"
  large="$(scale_time "$SCALE_LARGE" "$limit")"
  case "$large" in
    timeout)
      echo "decisive: $SCALE_LARGE locals not analysed within ${SCALE_RATIO}x the ${small}s of $SCALE_SMALL"
      return 1 ;;
    fail|'') echo "  $SCALE_LARGE locals: $large"; awk 'NR<=10' "$WORK/scale.out"; return 2 ;;
  esac
  SCALE_REPORT="$SCALE_SMALL locals ${small}s, $SCALE_LARGE locals ${large}s (bound ${limit}s)"
  return 0
}
if ! scale_check; then
  printf '%s\n' "SLOW OR FAILED: closure facts for $SCALE_SMALL and $SCALE_LARGE locals"
  exit 1
fi
printf '  closure facts scale with the locals: %s\n' "$SCALE_REPORT"
invalid_mutant() {
  echo "INVALID MUTANT: $*"
  [ "${_PM_ARMED:-0}" = 1 ]
}
mutation_check() {
  local rc
  if ! build_port; then
    invalid_mutant "closure driver failed to build"
    return $?
  fi
  if compare_fixtures && refusal_check; then
    return 0
  else
    rc=$?
    if [ "$rc" -ne 1 ]; then
      invalid_mutant "closure oracle or driver could not run"
      return $?
    fi
    return 1
  fi
}

# An uncompilable mutant is not evidence that semantic facts changed.
check_implicit_self_mutant() {
  if ! build_port; then
    echo 'INVALID: implicit-self mutant did not build'
    return 0
  fi
  local fixture=bench/fixtures/semclos_implicit_self.iyi
  if ! IYI_PATH="$PRELUDE_PATH" "$ORACLE" "$fixture" > "$WORK/implicit.oracle" 2> "$WORK/implicit.err" ||
     ! "$PORT" "$fixture" > "$WORK/implicit.port" 2>> "$WORK/implicit.err"; then
    echo 'INVALID: implicit-self mutant did not analyse the fixture'
    return 0
  fi
  cmp -s "$WORK/implicit.oracle" "$WORK/implicit.port"
}

printf '%s\n' '== 3. Mutation proofs'
status=0
prove_mutation 'captured variable is omitted' "$REPO/src/compiler/semantic/closures.iyi" \
  'binding.captured = true' 'binding.captured = false' -- mutation_check || status=1
prove_mutation 'literal parameter does not shadow its outer variable' "$REPO/src/compiler/semantic/closures.iyi" \
  'proc_def.args.each do |arg|' '([] of Compiler::Syntax::Ast::Arg).each do |arg|' -- mutation_check || status=1
prove_mutation 'assignment does not declare a local' "$REPO/src/compiler/semantic/closures.iyi" \
  'bound = home.bind(ClosureBinding.new(ClosureVar.new(name, type)))' 'bound = ClosureBinding.new(ClosureVar.new(name, type))' -- mutation_check || status=1
prove_mutation 'blocks are independent closure contexts' "$REPO/src/compiler/semantic/closures.iyi" \
  'while current.kind == FrameKind::Block' 'while false && current.kind == FrameKind::Block' -- mutation_check || status=1
prove_mutation 'instance variable does not capture self' "$REPO/src/compiler/semantic/closures.iyi" \
  'def visit(node : InstanceVar) : Bool
    capture_self' 'def visit(node : InstanceVar) : Bool
    nil' -- mutation_check || status=1
prove_mutation 'implicit instance call does not capture self' "$REPO/src/compiler/semantic/closures.iyi" \
  'capture_self if node.is_a?(Call) && node.as(Call).obj.nil? && implicit_self_call?(node.as(Call))' \
  'nil' -- check_implicit_self_mutant || status=1
prove_mutation 'reassignment after capture is not mutable' "$REPO/src/compiler/semantic/closures.iyi" \
  'elsif assignment && binding.captured' 'elsif false && assignment && binding.captured' -- mutation_check || status=1
prove_mutation 'changing captured variable is not refused' "$REPO/src/compiler/semantic/closures.iyi" \
  'if binding.assigned_types.size > 1' 'if false && binding.assigned_types.size > 1' -- mutation_check || status=1
prove_mutation 'shadowed parameters lose outer insertion order' "$REPO/src/compiler/semantic/closures.iyi" \
  'frame = @parent' 'frame = (false ? @parent : nil)' -- mutation_check || status=1
prove_mutation 'loop assignment is not mutable' "$REPO/src/compiler/semantic/closures.iyi" \
  'binding.variable.mutably = true if @h_while' 'binding.variable.mutably = false if @h_while' -- mutation_check || status=1
prove_mutation 'a block written in a loop is in that loop' "$REPO/src/compiler/semantic/closures.iyi" \
  $'if node.unpacks\n    node.body.accept(ClosureWalk.new(@facts, @visitor, frame, false, true))' $'if node.unpacks\n    node.body.accept(ClosureWalk.new(@facts, @visitor, frame, @h_while, true))' -- mutation_check || status=1
prove_mutation 'a proc literal written in a loop is in that loop' "$REPO/src/compiler/semantic/closures.iyi" \
  'proc_def.body.accept(ClosureWalk.new(@facts, @visitor, frame))' 'proc_def.body.accept(ClosureWalk.new(@facts, @visitor, frame, @h_while))' -- mutation_check || status=1
prove_mutation 'an assignment in the condition of a loop is in the loop' "$REPO/src/compiler/semantic/closures.iyi" \
  '    node.cond.accept(self)
    @h_while = true' '    @h_while = true
    node.cond.accept(self)' -- mutation_check || status=1
prove_mutation 'captured block argument is omitted from its def frame' "$REPO/src/compiler/semantic/closures.iyi" \
  'if block_arg = def_node.block_arg' 'if block_arg = (false ? def_node.block_arg : nil)' -- mutation_check || status=1
prove_mutation 'block locals are owned by the enclosing frame' "$REPO/src/compiler/semantic/closures.iyi" \
  $'if node.unpacks\n    node.body.accept(ClosureWalk.new(@facts, @visitor, frame, false, true))' $'if node.unpacks\n    node.body.accept(ClosureWalk.new(@facts, @visitor, @frame, false, true))' -- mutation_check || status=1
prove_mutation 'a proc that captures a variable has no closure context' "$REPO/src/compiler/semantic/closures.iyi" \
  'break if part.node.node_id == owner_context.node.node_id
            part.closure = true if part.kind == FrameKind::Proc' \
  'break if part.node.node_id == owner_context.node.node_id
            part.closure = false if part.kind == FrameKind::Proc' -- mutation_check || status=1
prove_mutation 'program frame omits captured thread block' "$REPO/src/compiler/semantic/closures.iyi" \
  'roots << {frame, "top"} if frame.kind == FrameKind::Program' 'roots << {frame, "top"} if false && frame.kind == FrameKind::Program' -- mutation_check || status=1
local_flow_mutant() {
  if ! build_port; then
    invalid_mutant "closure driver failed to build"
    return $?
  fi
  local rc=0
  local_flow_check || rc=$?
  if [ "$rc" -gt 1 ]; then
    invalid_mutant "closure driver could not run"
    return $?
  fi
  return "$rc"
}
LOCAL_FLOW="$REPO/src/compiler/semantic/local_flow.iyi"
prove_mutation "a loop's end reaches no read at its start" "$LOCAL_FLOW" \
  '    turn(around, @state) if @live' '    nil' -- local_flow_mutant || status=1
prove_mutation "a next reaches no read at the loop's start" "$LOCAL_FLOW" \
  '    around.nexts.each { |left| turn(around, left) }' '    nil' -- local_flow_mutant || status=1
prove_mutation 'one way of a branch alone reaches what follows it' "$LOCAL_FLOW" \
  '      join_state(@state, after) if after_live' '      nil' -- local_flow_mutant || status=1
prove_mutation 'a condition says nothing of the locals it mentions' "$LOCAL_FLOW" \
  '    return unless @live
    forget(@state, met)' '    return unless @live' -- local_flow_mutant || status=1
prove_mutation 'code behind a call that never returns is followed' "$LOCAL_FLOW" \
  '    @live = false if ends' '    nil' -- local_flow_mutant || status=1
prove_mutation 'a jump leaves an ensure unrun' "$LOCAL_FLOW" \
  '        forget(left, @ensured[i])' '        nil' -- local_flow_mutant || status=1
prove_mutation "a block's parameter is the variable around it" "$LOCAL_FLOW" \
  '    forget(@state, own)' '    nil' -- local_flow_mutant || status=1
prove_mutation 'the locals a block binds itself are not followed' "$LOCAL_FLOW" \
  '    track_own(block)' '    nil' -- local_flow_mutant || status=1
prove_mutation "a block's own local is there when the block is run again" "$LOCAL_FLOW" \
  '          left[i] = held ? without(left[i], around) : nil' '          left[i] = without(left[i], around)' -- local_flow_mutant || status=1
prove_mutation 'a local first bound in a while has nothing of the turn before' "$LOCAL_FLOW" \
  '      entry[i] = Reaching.new(nil, around, list) if list || turns' \
  '      entry[i] = Reaching.new(nil, around, list) if list' -- local_flow_mutant || status=1
prove_mutation 'a branch the test before it rules out is followed' "$LOCAL_FLOW" \
  '    if @visitor.ruled_out[arm]?' '    if false' -- local_flow_mutant || status=1
prove_mutation 'no def is marked as one whose locals took a second type' "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @speculation.widened.add(owner.object_id)' '      nil' -- local_flow_mutant || status=1
scale_mutation_check() {
  if ! build_port; then
    invalid_mutant "closure driver failed to build"
    return $?
  fi
  scale_check
}
# The mutant is finish as af6d7f806 left it: every visible name listed again, kept unique with includes?.
prove_mutation 'a frame lists every visible name again' "$REPO/src/compiler/semantic/closures.iyi" \
  '  def visible_bindings : Array(ClosureBinding)' '  def visible_bindings : Array(ClosureBinding)
    ordered = [] of ClosureBinding
    visible_names.each do |name|
      if binding = local?(name)
        ordered << binding
      end
    end
    ordered
  end

  def visible_names : Array(String)
    names = if parent = @parent
              parent.visible_names
            else
              [] of String
            end
    @bindings.each do |binding|
      names << binding.variable.name unless names.includes?(binding.variable.name)
    end
    names
  end

  def own_visible_bindings : Array(ClosureBinding)' -- scale_mutation_check || status=1
if [ "$status" -ne 0 ]; then
  printf '%s\n' '== SOME CLOSURE CHECKS FAILED'
  exit 1
fi
printf '%s\n' '== ALL CLOSURE CHECKS PASSED'

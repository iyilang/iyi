#!/usr/bin/env bash
# x86_64 Windows exception funclets gate (src/compiler/native/AMD64.md, "Exception funclets"). Every host compiles
# the Windows start code and the funclet fixture fixtures/native_win64_eh/eh_core.ir with the native backend, builds
# its twin (the same module compiled by clang) and the fixture's clang-compiled C++ half, and reads the native
# object's C++ exception tables and funclet code back with fixtures/native_win64_eh/check_eh.py, held to what the
# backend states, to the IR's catchswitches and to clang's tables for the same IR. It links the native image and the
# twin's through the PE executable linker (with the stand-in runtime, whose printf both halves call) and inspects
# both images with fixtures/native_pe/check_pe.py. Windows x86_64 also runs them: each must print eh_core.expected
# and exit 0. Then the mutation proofs.
#
#   bash bench/native_win64_eh_exercise.sh
#   NATIVE_WIN64_EH_COMPILE_ONLY=1 bash bench/native_win64_eh_exercise.sh   on Windows x86_64, what any other host runs
set -u
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
source "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a working python3 or python is required" >&2
  exit 1
fi
source "$REPO/bench/lib/bounded_run.sh" || exit 1

WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-win64-eh.XXXXXX") || exit 1
RESTORE_FILE=""
RESTORE_BACKUP=""
restore_all() {
  if [ -n "$RESTORE_FILE" ] && ! cp "$RESTORE_BACKUP" "$RESTORE_FILE"; then
    echo "could not restore $RESTORE_FILE; backup kept at $RESTORE_BACKUP" >&2
    return 1
  fi
  rm -rf "$WORK"
}
trap restore_all EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

failed=0
fail() { echo "FAIL: $*"; failed=1; }
# Every program this gate runs runs under one bound.
RUN_SECONDS=20
# run_program EXE PREFIX: bounded_run under RUN_SECONDS, saying which program the bound ended.
run_program() {
  local rc
  bounded_run "$RUN_SECONDS" "$1" "$2"
  rc=$?
  [ "$rc" -ne 1 ] || echo "TIMEOUT: $(basename "$1") did not finish within $RUN_SECONDS s"
  [ "$rc" -ne 2 ] || echo "NOT RUN: $(basename "$1") could not be started or observed"
  return "$rc"
}
EFIX="$REPO/bench/fixtures/native_win64_eh"
WFIX="$REPO/bench/fixtures/native_win64_cg"
IYI="$REPO/bin/iyi"
DRV="$WORK/native_cg$EXE"
LINKER="$WORK/link_pe$EXE"
ENTRY=__iyi_start
TABLE="$REPO/src/compiler/native/link/pe_imports.iyi"
EXPECTED="$EFIX/eh_core.expected"
printf 'revision: %s\n' "$(git rev-parse HEAD)"

# clang compiles the twin, the C++ half and the stand-in runtime.
root=$REPO
work=$WORK
HOSTED_COMPILER=$IYI
source "$REPO/bench/lib/native_pe.sh" || exit 1
pe_find_tools

runs=0
if [ "$HOST_ID" = windows-x86_64 ] && [ "${NATIVE_WIN64_EH_COMPILE_ONLY:-0}" != 1 ]; then
  if [ -n "$clang_tool" ]; then
    runs=1
  else
    fail "clang is required on Windows x86_64: it compiles the twin, the C++ half and the stand-in runtime"
  fi
else
  host_limited "x86_64 Windows executables run on Windows x86_64 only; this host compiles the fixture, reads its tables and links the images"
fi

build_tool() {
  local output=$1 tool=$2
  "$IYI" build -o "$(native_path "$output")" "$(native_path "$REPO/src/compiler/tools/$tool.iyi")" >"$WORK/build.$(basename "$output").log" 2>&1 \
    && [ -f "$output" ]
}

echo "== 1. build the drivers with the hosted compiler"
if ! build_tool "$DRV" native_cg; then
  cat "$WORK/build.$(basename "$DRV").log"
  echo "FAIL: the native_cg driver does not build"
  exit 1
fi
if ! build_tool "$LINKER" link_pe; then
  cat "$WORK/build.$(basename "$LINKER").log"
  echo "FAIL: the link_pe driver does not build"
  exit 1
fi

# native_object DRV OBJ: eh_core.ir compiled by DRV. 0 when an object was written.
native_object() {
  local drv=$1 obj=$2
  rm -f "$obj"
  "$drv" obj "$(native_path "$EFIX/eh_core.ir")" "$(native_path "$obj")" >"$obj.log" 2>&1 && [ -s "$obj" ]
}

echo "== 2. the start code and the fixture compile with the native backend"
START="$WORK/start.obj"
NATIVE="$WORK/eh_core.obj"
if ! "$DRV" obj "$(native_path "$REPO/src/compiler/native/rt/start_windows_x86_64.ir")" "$(native_path "$START")" >"$WORK/start.log" 2>&1 || [ ! -s "$START" ]; then
  cat "$WORK/start.log"
  echo "FAIL: the Windows start code does not compile with the native backend"
  exit 1
fi
if ! native_object "$DRV" "$NATIVE"; then
  cat "$NATIVE.log"
  echo "FAIL: eh_core.ir does not compile with the native backend"
  exit 1
fi
echo "  start.obj and eh_core.obj"

# The twin: eh_core.ir in LLVM's text. The module line goes, the IR text's `\x01` is LLVM's `\01`, a phi's incoming
# block loses its `label` keyword, the internal convention is C's (both sides of each call are the twin's), and a
# call that a trailing `; funclet %pad` places in a funclet takes LLVM's operand bundle, before `to label` in an
# invoke.
TWIN="$WORK/twin.obj"
CPP="$WORK/cpp.obj"
RT="$WORK/rt_win64.obj"
have_clang=0
echo "== 3. the twin, the C++ half and the stand-in runtime, by clang"
if [ -z "$clang_tool" ]; then
  host_limited "no clang writes a COFF object here; the tables are read without clang's to compare, and nothing is linked"
else
  sed -e '/^module "/d' -e 's/\\x01/\\01/g' -e 's/ iyicc / /g' -e '/ = phi /s/, label %/, %/g' \
    -e 's/^\(.* invoke .*\) to label \(.*[^ ]\) *; funclet \(%[A-Za-z0-9_.]*\)$/\1 [ "funclet"(token \3) ] to label \2/' \
    -e 's/^\(.*[^ ]\) *; funclet \(%[A-Za-z0-9_.]*\)$/\1 [ "funclet"(token \2) ]/' \
    "$EFIX/eh_core.ir" >"$WORK/twin.ll"
  if ! "$clang_tool" -c --target=x86_64-pc-windows-msvc -O0 -Wno-override-module -x ir -o "$(native_path "$TWIN")" "$(native_path "$WORK/twin.ll")" >"$TWIN.clang" 2>&1; then
    cat "$TWIN.clang"
    fail "clang does not compile the twin"
  elif ! "$clang_tool" -c --target=x86_64-pc-windows-msvc -O1 -fexceptions -fcxx-exceptions -funwind-tables \
      -o "$(native_path "$CPP")" "$(native_path "$EFIX/eh_core_cpp.cpp")" >"$CPP.clang" 2>&1; then
    cat "$CPP.clang"
    fail "clang does not compile the C++ half"
  elif ! "$clang_tool" -c --target=x86_64-pc-windows-msvc -O2 -ffreestanding -fno-builtin -funwind-tables \
      -o "$(native_path "$RT")" "$(native_path "$WFIX/rt_win64.c")" >"$RT.clang" 2>&1; then
    cat "$RT.clang"
    fail "clang does not compile the stand-in runtime"
  else
    have_clang=1
    echo "  twin.obj, cpp.obj and rt_win64.obj"
  fi
fi

# check_tables DRV: eh_core.ir, compiled by DRV, has the exception tables the backend states, every IR function in
# which a reached invoke unwinds to a pad has them, each try lists its catchswitch's handlers in the IR's order,
# each catch funclet resumes at a catchret's continuation block (DRV's `native_cg layout`), and with clang at hand
# the tables are clang's for the same IR. The object's bytes are the evidence, so this detector measures on every
# host. Returns 0 when the tables hold, 1 when they do not and 124 when nothing could be read. EH_TWIN=0 leaves
# clang's tables out.
check_tables() {
  local obj="$WORK/tables.obj" layout="$WORK/tables.layout" status
  local -a twin=()
  native_object "$1" "$obj" || { cat "$obj.log"; return 124; }
  "$1" layout "$(native_path "$EFIX/eh_core.ir")" >"$layout" 2>"$layout.log" || { cat "$layout.log"; return 124; }
  [ "$have_clang" -eq 0 ] || [ "${EH_TWIN:-1}" = 0 ] || twin=(--twin "$(native_path "$TWIN")")
  "$PY" "$(native_path "$EFIX/check_eh.py")" "$(native_path "$obj")" --ir "$(native_path "$EFIX/eh_core.ir")" \
    --layout "$(native_path "$layout")" ${twin[@]+"${twin[@]}"}
  status=$?
  case "$status" in
    0 | 1) return "$status" ;;
    *) return 124 ;;
  esac
}
# check_tables_ir DRV: check_tables held to the IR alone, without clang's tables, as on a host with no clang.
check_tables_ir() {
  EH_TWIN=0 check_tables "$1"
}
# check_continuation DRV: check_tables, where a mismatch counts only when a catch-all handler's funclet (whose
# catch object no slot check reads) resumes where no catchret continuation begins. 1 then; 124 for another mismatch.
check_continuation() {
  local status
  check_tables "$1" >"$WORK/continuation.log" 2>&1
  status=$?
  cat "$WORK/continuation.log"
  [ "$status" -eq 1 ] || return "$status"
  grep -q "the catch-all handler's funclet resumes the function at" "$WORK/continuation.log" && return 1
  return 124
}
# check_phipad DRV: phipad.ir, two invokes unwinding to a catchswitch behind a phi, is refused by name. Returns 0
# for that refusal, 1 when an object is written (the invokes lowered as plain calls, with no tables), and 124 for
# anything else.
check_phipad() {
  local obj="$WORK/phipad.obj"
  rm -f "$obj"
  "$1" obj "$(native_path "$EFIX/phipad.ir")" "$(native_path "$obj")" >"$obj.log" 2>&1
  if [ -s "$obj" ]; then
    echo "phipad.ir compiled to an object: its pad behind a phi was not refused"
    return 1
  fi
  cat "$obj.log"
  grep -q '^native_cg: phipad: a pad is not the first instruction of block %rescue' "$obj.log" && return 0
  return 124
}

# check_liveness DRV: every function of eh_core.ir gets the same registers from the rows the coalescer carries as from
# rows solved anew (IYI_NATIVE_LIVENESS). Returns 0 when each does, 1 when one does not and 124 when nothing was read.
check_liveness() {
  local name mode count=0 differ=0
  for name in $(sed -n 's/^define .*@\([A-Za-z0-9_]*\)(.*/\1/p' "$EFIX/eh_core.ir" | tr -d '\r'); do
    for mode in carry solve; do
      IYI_NATIVE_LIVENESS=$mode "$1" mir "$(native_path "$EFIX/eh_core.ir")" "$name" >"$WORK/liveness.$mode" 2>&1 ||
        { cat "$WORK/liveness.$mode"; return 124; }
    done
    count=$((count + 1))
    if ! cmp -s "$WORK/liveness.carry" "$WORK/liveness.solve"; then
      echo "$name: carried and solved liveness give different code"
      diff "$WORK/liveness.carry" "$WORK/liveness.solve" | head -n 4
      differ=1
    fi
  done
  [ "$count" -gt 0 ] || { echo "no function was read"; return 124; }
  [ "$differ" -eq 0 ] || return 1
  echo "$count functions: carried and solved liveness give the same code"
}

# check_object DRV: DRV compiles eh_core.ir. Returns 0 when it writes an object, 1 when it refuses the module by
# name (native_cg's `native_cg: <reason>` and status 1), and 124 for anything else.
check_object() {
  local obj="$WORK/object.obj" status
  native_object "$1" "$obj"
  status=$?
  [ "$status" -eq 0 ] && return 0
  cat "$obj.log"
  if [ ! -s "$obj" ] && grep -q '^native_cg: ' "$obj.log"; then
    return 1
  fi
  return 124
}

echo "== 4. the native object's exception tables read back as the backend states them$([ "$have_clang" -eq 1 ] && echo ", and as clang's")"
if check_tables "$DRV" >"$WORK/tables.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/tables.log"
else
  cat "$WORK/tables.log"
  fail "the exception tables of eh_core.obj"
fi
if check_liveness "$DRV" >"$WORK/liveness.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/liveness.log"
else
  cat "$WORK/liveness.log"
  fail "the liveness rows of eh_core.ir"
fi
if check_phipad "$DRV" >"$WORK/phipad.log" 2>&1; then
  echo "  phipad.ir: refused by name, a pad behind a phi"
else
  cat "$WORK/phipad.log"
  fail "phipad.ir is not refused by name"
fi

# link_image LINKER OUT OBJ...: the objects behind the native start code, by the PE executable linker.
link_image() {
  local linker=$1 out=$2 obj
  shift 2
  local -a inputs=("$(native_path "$START")")
  for obj in "$@"; do
    inputs+=("$(native_path "$obj")")
  done
  "$linker" link "$(native_path "$out")" "$ENTRY" "${inputs[@]}" >"$out.link.log" 2>&1
}
# inspect_image IMAGE: check_pe.py on a linked image, held to the import count the linker reported.
inspect_image() {
  "$PY" "$(native_path "$REPO/bench/fixtures/native_pe/check_pe.py")" "$(native_path "$1")" --table "$(native_path "$TABLE")" \
    --imports "$(sed -n 's/^LINKED .* imports \([0-9]*\) dlls .*/\1/p' "$1.link.log" | tr -d '\r')"
}
# expected_run PREFIX: the run recorded at PREFIX printed eh_core.expected, line ends aside, and exited 0.
expected_run() {
  [ "$(tr -d '\r' <"$1.out")" = "$(tr -d '\r' <"$EXPECTED")" ] && [ "$(cat "$1.status")" = 0 ]
}
# show_run PREFIX: how the run recorded at PREFIX differs from eh_core.expected.
show_run() {
  echo "status $(cat "$1.status"), output against eh_core.expected:"
  diff <(tr -d '\r' <"$1.out") <(tr -d '\r' <"$EXPECTED") | head -n 8
}

NATIVE_EXE="$WORK/eh_core.exe"
TWIN_EXE="$WORK/eh_twin.exe"
linked=0
if [ "$have_clang" -eq 1 ]; then
  echo "== 5. both images link through the PE executable linker and pass inspection"
  linked=1
  for pair in "$NATIVE_EXE:$NATIVE" "$TWIN_EXE:$TWIN"; do
    image=${pair%%:*}
    obj=${pair#*:}
    if ! link_image "$LINKER" "$image" "$obj" "$CPP" "$RT"; then
      cat "$image.link.log"
      fail "$(basename "$image") does not link"
      linked=0
    elif inspect_image "$image" >"$image.inspect" 2>&1; then
      echo "  $(basename "$image"): $(tr -d '\r' <"$image.inspect" | tail -n 1)"
    else
      cat "$image.inspect"
      fail "$(basename "$image") does not pass inspection"
      linked=0
    fi
  done
else
  host_limited "the images need clang's twin, C++ half and runtime; nothing is linked or inspected"
fi

# check_run DRV: eh_core.ir, compiled by DRV and linked through the PE executable linker with the C++ half and the
# stand-in runtime, prints eh_core.expected and exits 0. A run that ends otherwise, or not within the bound, is a
# mismatch. Returns 0 for a match, 1 for a mismatch and 124 when it could not be measured.
check_run() {
  local obj="$WORK/run.obj" exe="$WORK/run.exe" rc
  native_object "$1" "$obj" || { cat "$obj.log"; return 124; }
  link_image "$LINKER" "$exe" "$obj" "$CPP" "$RT" || { cat "$exe.link.log"; return 124; }
  run_program "$exe" "$WORK/run"
  rc=$?
  [ "$rc" -ne 2 ] || return 124
  if [ "$rc" -eq 1 ] || ! expected_run "$WORK/run"; then
    show_run "$WORK/run"
    return 1
  fi
  return 0
}

if [ "$runs" -eq 1 ] && [ "$linked" -eq 1 ]; then
  echo "== 6. both images print eh_core.expected and exit 0"
  for image in "$NATIVE_EXE" "$TWIN_EXE"; do
    prefix=${image%.exe}
    run_program "$image" "$prefix"
    if expected_run "$prefix"; then
      echo "  $(basename "$image"): $(wc -l <"$EXPECTED" | tr -d ' ') lines equal to eh_core.expected"
    else
      show_run "$prefix"
      fail "$(basename "$image") does not print eh_core.expected"
    fi
  done
elif [ "$runs" -eq 1 ]; then
  fail "the images did not link, so nothing ran"
else
  host_limited "the runs of both images need Windows x86_64"
fi

# A detector returns 0 for a match, 1 for a real mismatch and 124 for an invalid setup. prove_mutation's sixth
# argument says where the detector measures: `run` for one that runs an x86_64 Windows program, which every other
# host reports as host-limited, and `any` for one that reads the object (with clang's tables to compare where clang
# is at hand), which measures everywhere.
mutation_total=0
mutation_caught=0
mutation_limited=0
prove_mutation() {
  local name=$1 file="$REPO/$2" old=$3 new=$4 check=$5 where=${6:-run}
  local backup mut patch_status check_status
  mutation_total=$((mutation_total + 1))
  if [ "$where" = run ] && [ "$runs" -ne 1 ]; then
    host_limited "mutation $name: its detector runs an x86_64 Windows program"
    mutation_limited=$((mutation_limited + 1))
    return 0
  fi
  "$check" "$DRV" >"$WORK/mutation-baseline.log" 2>&1
  check_status=$?
  if [ "$check_status" -ne 0 ]; then
    cat "$WORK/mutation-baseline.log"
    fail "mutation $name: INVALID pristine detector (status $check_status)"
    return 1
  fi
  backup="$WORK/backup.$mutation_total.$RANDOM"
  if ! cp "$file" "$backup"; then
    fail "mutation $name: cannot back up $file"
    return 1
  fi
  RESTORE_FILE=$file
  RESTORE_BACKUP=$backup
  "$PY" - "$(native_path "$file")" "$old" "$new" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
old, new = (value.encode("utf-8") for value in sys.argv[2:])
data = path.read_bytes()
count = data.count(old)
if count != 1:
    print(f"mutation text must occur exactly once, found {count}", file=sys.stderr)
    sys.exit(3)
if old == new:
    print("PATCH CHANGED NOTHING", file=sys.stderr)
    sys.exit(4)
path.write_bytes(data.replace(old, new, 1))
PY
  patch_status=$?
  mut="$WORK/mutant.$mutation_total.$RANDOM$EXE"
  if [ "$patch_status" -ne 0 ]; then
    fail "mutation $name: INVALID patch (status $patch_status)"
  elif ! build_tool "$mut" native_cg; then
    tail -n 20 "$WORK/build.$(basename "$mut").log"
    fail "mutation $name: INVALID mutant native_cg build"
  else
    "$check" "$mut" >"$WORK/mutation-check.log" 2>&1
    check_status=$?
    case "$check_status" in
      0) fail "mutation $name: NOT caught" ;;
      1)
        mutation_caught=$((mutation_caught + 1))
        echo "caught: $name"
        sed -e 's/^/    /' "$WORK/mutation-check.log" | head -n 6
        ;;
      *)
        cat "$WORK/mutation-check.log"
        fail "mutation $name: INVALID detector setup (status $check_status)"
        ;;
    esac
  fi
  if ! cp "$RESTORE_BACKUP" "$RESTORE_FILE"; then
    echo "could not restore $RESTORE_FILE; backup kept at $RESTORE_BACKUP" >&2
    exit 1
  fi
  RESTORE_FILE=""
  RESTORE_BACKUP=""
}

echo "== 7. mutations are each caught"
ISEL=src/compiler/native/amd64/isel.iyi
LOWER=src/compiler/native/lower.iyi
FRAME=src/compiler/native/amd64/win64.iyi
ENCODE=src/compiler/native/amd64/encode_fn.iyi
DRIVER=src/compiler/native/driver.iyi
ALLOC=src/compiler/native/regalloc_linear.iyi
# Each fault is proved twice where the tables show it: by the run, and by the tables on every host.
STATE_OLD='      call.eh_state = plan.invoke_state[i] # eh-invoke-state'
STATE_NEW='      call.eh_state = plan.invoke_state[i] + 1 # eh-invoke-state'
HANDLER_OLD='    put_word(b, t.handlers.size.to_i64) # eh-try-handlers'
HANDLER_NEW='    put_word(b, t.handlers.size.to_i64 - 1) # eh-try-handlers'
PARENT_OLD='    parent.imm = eh.parent_rbp # funclet-parent-rbp'
PARENT_NEW='    parent.imm = eh.parent_rbp + 8_i64 # funclet-parent-rbp'
ROW_OLD='    rows << {index, starts[k], k + 1 < starts.size ? starts[k + 1] : size, at} # funclet-unwind-row'
ROW_NEW='    rows << {index, starts[k], k + 1 < starts.size ? starts[k + 1] : size, at} if k == 0 # funclet-unwind-row'
SHADOW_OLD='  offset = 32_i64 if fn.eh && offset < 32_i64 # eh-shadow-floor'
SHADOW_NEW='  offset = 32_i64 if fn.eh && offset < 0_i64 # eh-shadow-floor'
ORDER_OLD='    t.handlers.each do |h|
      put_word(b, h.adjectives)'
ORDER_NEW='    t.handlers.reversed.each do |h|
      put_word(b, h.adjectives)'
PFO_OLD='    fl.parent_frame_offset = alloc + 8_i64 * (1_i64 + gprs.size.to_i64) + 16_i64 # funclet-parent-frame-offset'
PFO_NEW='    fl.parent_frame_offset = alloc + 8_i64 + 16_i64 # funclet-parent-frame-offset'
FGPR_OLD='          gprs << op.reg if gpool.includes?(op.reg) && !gprs.includes?(op.reg)'
FGPR_NEW='          gprs << op.reg if false && gpool.includes?(op.reg) && !gprs.includes?(op.reg)'
FXMM_OLD='          fprs << op.reg if fpool.includes?(op.reg) && !fprs.includes?(op.reg)'
FXMM_NEW='          fprs << op.reg if false && fpool.includes?(op.reg) && !fprs.includes?(op.reg)'
DISP_OLD='      put_word(b, h.catch_slot >= 0 ? f.offsets[h.catch_slot] : 0_i64) # catch-object-offset'
DISP_NEW='      put_word(b, h.catch_slot >= 0 ? f.offsets[h.catch_slot] + 8_i64 : 0_i64) # catch-object-offset'
prove_mutation "state numbering: an invoke's call has the state after its own (run)" "$ISEL" "$STATE_OLD" "$STATE_NEW" check_run
prove_mutation "try map: a try lists one handler fewer than it has (run)" "$FRAME" "$HANDLER_OLD" "$HANDLER_NEW" check_run
prove_mutation "funclet frame: a catch funclet's rbp is 8 bytes above its parent's (run)" "$FRAME" "$PARENT_OLD" "$PARENT_NEW" check_run
prove_mutation "unwind data: a funclet has no row of the function table (run)" "$DRIVER" "$ROW_OLD" "$ROW_NEW" check_run
prove_mutation "state numbering: an invoke's call has the state after its own (tables)" "$ISEL" "$STATE_OLD" "$STATE_NEW" check_tables any
prove_mutation "try map: a try lists one handler fewer than it has (tables)" "$FRAME" "$HANDLER_OLD" "$HANDLER_NEW" check_tables any
prove_mutation "funclet frame: a catch funclet's rbp is 8 bytes above its parent's (tables)" "$FRAME" "$PARENT_OLD" "$PARENT_NEW" check_tables any
prove_mutation "unwind data: a funclet has no row of the function table (tables)" "$DRIVER" "$ROW_OLD" "$ROW_NEW" check_tables any
prove_mutation "epilogue: a call just before an epilogue has no nop after it, so the unwinder takes its frame for one in its epilogue (run)" "$ENCODE" \
  '        if (op == XOp::SpAdjust && inst.imm > 0_i64) || op == XOp::Pop || op == XOp::PopFp || op == XOp::Ret # call-epilogue-nop' \
  '        if false # call-epilogue-nop' \
  check_run
prove_mutation "reachability: the funclet analysis reads the blocks the entry does not reach, so quiet's unreachable pads are refused" "$ISEL" \
  '    eh_blocks = reachable # eh-reachable-blocks' \
  '    eh_blocks = reachable.map { |_| true } # eh-reachable-blocks' \
  check_object any
prove_mutation "frame: a function with funclets keeps no shadow space under its slots, so zero_disp's catch object is at displacement 0 (run)" "$FRAME" "$SHADOW_OLD" "$SHADOW_NEW" check_run
prove_mutation "frame: a function with funclets keeps no shadow space under its slots, so zero_disp's catch object is at displacement 0 (tables)" "$FRAME" "$SHADOW_OLD" "$SHADOW_NEW" check_tables any
prove_mutation "handler map: a try's handlers are written in reverse order (run)" "$FRAME" "$ORDER_OLD" "$ORDER_NEW" check_run
prove_mutation "handler map: a try's handlers are written in reverse order (tables, against the IR)" "$FRAME" "$ORDER_OLD" "$ORDER_NEW" check_tables any
prove_mutation "funclet frame: ParentFrameOffset counts no push but rbp's, wrong for nest_in_catch's funclet (run)" "$FRAME" "$PFO_OLD" "$PFO_NEW" check_run
prove_mutation "funclet frame: ParentFrameOffset counts no push but rbp's, wrong for nest_in_catch's funclet (tables)" "$FRAME" "$PFO_OLD" "$PFO_NEW" check_tables any
prove_mutation "liveness: an invoke's block has no catchret continuation as a successor, so back's values die at the call (run)" "$ALLOC" \
  '  block.eh_succs.each { |s| acc << s }' \
  '  block.eh_succs.each { |s| acc << s if false }' \
  check_run
prove_mutation "liveness: an invoke's call does not cross what its catchret continuation reads, so loopvar's phi copies after the call end %i and %j there (run)" "$ALLOC" \
  '      live[w] = live[w] | unwind[w] # unwind-live-at-call' \
  '      live[w] = live[w] # unwind-live-at-call' \
  check_run
RESCUE_OLD='          written = unwinds && @fn.blocks[p].eh_succs.includes?(pending[i]) ? ahead : kills # unwind-kill-edge'
RESCUE_NEW='          written = kills # unwind-kill-edge'
prove_mutation "liveness: a value the invoke's block writes after the call does not come into the block for its rescue, so loopold's %b takes %old's register (run)" "$ALLOC" "$RESCUE_OLD" "$RESCUE_NEW" check_run
prove_mutation "liveness: a value the invoke's block writes after the call does not come into the block for its rescue (carried rows)" "$ALLOC" "$RESCUE_OLD" "$RESCUE_NEW" check_liveness any
prove_mutation "liveness: a value the invoke's block writes after the call does not come into the block for its rescue (solved rows)" "$ALLOC" \
  '^ 18446744073709551615_u64)) if !unwind.empty? # unwind-live-into-block' \
  '^ 18446744073709551615_u64)) if false # unwind-live-into-block' \
  check_liveness any
prove_mutation "funclet frame: a funclet saves no callee-saved general register it writes (run)" "$FRAME" "$FGPR_OLD" "$FGPR_NEW" check_run
prove_mutation "funclet frame: a funclet saves no callee-saved general register it writes (tables)" "$FRAME" "$FGPR_OLD" "$FGPR_NEW" check_tables any
prove_mutation "funclet frame: a funclet saves no callee-saved xmm register it writes (tables)" "$FRAME" "$FXMM_OLD" "$FXMM_NEW" check_tables any
prove_mutation "handler map: a catch object's displacement is 8 bytes past its slot (run)" "$FRAME" "$DISP_OLD" "$DISP_NEW" check_run
prove_mutation "handler map: a catch object's displacement is 8 bytes past its slot (tables)" "$FRAME" "$DISP_OLD" "$DISP_NEW" check_tables any
prove_mutation "reachability: an unwind edge into a pad behind a phi is not followed, so phipad's invokes become plain calls with no tables" "$LOWER" \
  '      while j < insts.size && insts[j].op == Op::Phi' \
  '      while false && j < insts.size && insts[j].op == Op::Phi' \
  check_phipad any
prove_mutation "reachability: an unwind edge into a cleanuppad is not followed, so cleanup_inner has no tables (tables, the IR alone)" "$LOWER" \
  '(insts[j].op == Op::CatchSwitch || insts[j].op == Op::CleanupPad)' \
  '(insts[j].op == Op::CatchSwitch)' \
  check_tables_ir any
prove_mutation "funclet epilogue: a catch funclet frees 16 bytes more than it allocates (tables)" "$FRAME" \
  '          add.imm = alloc' \
  '          add.imm = alloc + 16_i64' \
  check_tables any
prove_mutation "funclet epilogue: a catch funclet restores no xmm register it saved, xmm_ret's xmm6 (tables)" "$FRAME" \
  '            m.defs << phys(fprs[k])
            out << m' \
  '            m.defs << phys(fprs[k])' \
  check_tables any
prove_mutation "funclet frame: a cleanup funclet's rbp is 8 bytes above its parent's (tables)" "$FRAME" "$PARENT_OLD" \
  '    parent.imm = fl.catch ? eh.parent_rbp : eh.parent_rbp + 8_i64 # funclet-parent-rbp' \
  check_tables any
prove_mutation "catchret: a catch funclet's continuation address is 4 bytes past its block, on a catch-all handler (tables)" "$ENCODE" \
  '      delta = block_offsets[f.target] - (f.at + size.to_i64)' \
  '      delta = block_offsets[f.target] - (f.at + size.to_i64) + (f.at >= 2_i64 && @bytes[(f.at - 1_i64).to_i32] == 0x05_u8 && @bytes[(f.at - 2_i64).to_i32] == 0x8D_u8 ? 4_i64 : 0_i64)' \
  check_continuation any
printf 'mutations: %s total, %s caught, %s host-limited\n' "$mutation_total" "$mutation_caught" "$mutation_limited"
[ "$mutation_total" -eq 32 ] || fail "the mutation inventory is not 32"
if [ "$runs" -eq 1 ]; then
  [ "$mutation_caught" -eq 32 ] || fail "not every mutation was caught"
else
  [ "$mutation_limited" -eq 13 ] || fail "the host-limited mutation inventory is incomplete"
  [ "$mutation_caught" -eq 19 ] || fail "not every mutation whose detector reads the object was caught"
fi

echo
if [ "$failed" -eq 0 ]; then
  echo "== THE NATIVE WIN64 EXCEPTION FUNCLET CHECKS PASS"
  exit 0
fi
echo "== SOME NATIVE WIN64 EXCEPTION FUNCLET CHECKS FAILED"
exit 1

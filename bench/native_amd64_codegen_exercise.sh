#!/usr/bin/env bash
# x86_64 Linux code generation gate. Every host compiles the native_cg fixtures retargeted to
# x86_64-unknown-linux-gnu and checks that each one ends as an ELF object or as a refusal that names its reason.
# Linux x86_64 also links and runs them: with cc and libc, and through the ELF executable linker with the natively
# compiled start code. It runs the System V conformance and hazard fixtures against cc-compiled C, a differential
# run of generated programs against a Python reference, and the mutation proofs.
#
#   bash bench/native_amd64_codegen_exercise.sh
#   NATIVE_AMD64_CODEGEN_RAISE=1 bash bench/native_amd64_codegen_exercise.sh   write the floor up to what was measured
#   NATIVE_AMD64_CODEGEN_COMPILE_ONLY=1 bash bench/native_amd64_codegen_exercise.sh   on Linux x86_64, what any other host runs
#
# bench/native_amd64_codegen.floor is exact: one row per fixture, `<fixture> <state> [<refusal>]`. The states, low
# to high, are `refused` (with the refusal's text), `run-equal-libc` (equal to the hosted twin linked by cc) and
# `run-equal` (equal through the ELF executable linker too). A fixture below its row fails; so does one above it,
# until its row is raised; so does a refusal whose text is not the row's; and an object whose program does not
# run equal is a failure whatever its row says. Nothing is in between.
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

FLOOR="$REPO/bench/native_amd64_codegen.floor"
RAISE="${NATIVE_AMD64_CODEGEN_RAISE:-0}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-amd64-codegen.XXXXXX") || exit 1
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
# Every program this gate runs, native, hosted or reference, runs under one bound.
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
FIX="$REPO/bench/fixtures/native_cg"
XFIX="$REPO/bench/fixtures/native_amd64_cg"
IYI="$REPO/bin/iyi"
DRV="$WORK/native_cg$EXE"
LINKER="$WORK/link_elf$EXE"
TRIPLE='target triple = "x86_64-unknown-linux-gnu"'
LAYOUT='target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"'
printf 'revision: %s\n' "$(git rev-parse HEAD)"

# Linux x86_64 runs what it builds. Any other host compiles, and checks objects and refusals;
# NATIVE_AMD64_CODEGEN_COMPILE_ONLY=1 takes that path on Linux x86_64 too, to check it where it can be compared.
runs=0
if [ "$HOST_ID" = linux-x86_64 ] && [ "${NATIVE_AMD64_CODEGEN_COMPILE_ONLY:-0}" != 1 ]; then
  if command -v cc >/dev/null 2>&1; then
    runs=1
    printf 'C compiler: %s\n' "$(cc --version | head -n 1)"
  else
    fail "cc is required on Linux x86_64: it links the fixtures and compiles the C half of the conformance fixture"
  fi
else
  host_limited "x86_64 Linux executables run on Linux x86_64 only; this host compiles the fixtures and checks objects and refusals"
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
if ! build_tool "$LINKER" link_elf; then
  cat "$WORK/build.$(basename "$LINKER").log"
  echo "FAIL: the link_elf driver does not build"
  exit 1
fi

# retarget IN OUT: the fixture with the x86_64 Linux triple and data layout.
retarget() {
  sed -e "s/^target triple = .*/$TRIPLE/" -e "s/^target datalayout = .*/$LAYOUT/" "$1" >"$2"
}

# emit DRV IR OBJ LOG: 0 when an object was written, 1 when the driver refused cleanly (exit 1, one reason line, no
# object), 2 for anything else.
emit() {
  local drv=$1 ir=$2 obj=$3 log=$4 status
  rm -f "$obj"
  "$drv" obj "$(native_path "$ir")" "$(native_path "$obj")" >"$log" 2>&1
  status=$?
  if [ "$status" -eq 0 ] && [ -s "$obj" ]; then
    return 0
  fi
  if [ "$status" -eq 1 ] && [ ! -e "$obj" ] && [ "$(wc -l <"$log" | tr -d ' ')" = 1 ] && grep -q '^native_cg: [^ ]*: ' "$log"; then
    return 1
  fi
  return 2
}

# The selector's fold fixtures (bench/fixtures/native_isel_fold, written for the aarch64 selector and generic IR: compares
# fused into their branch, overflow flags, immediates, indexed addresses, narrow arithmetic, selects, constant division)
# are fixtures here too, as fold_<name>, each with its hosted twin: the x86_64 selector folds the same shapes.
FOLD="$REPO/bench/fixtures/native_isel_fold"
mkdir -p "$WORK/fold"
if ! "$PY" "$(native_path "$FOLD/division_table.py")" "$(native_path "$WORK/fold")"; then
  fail "the division table of the fold fixtures was not generated"
fi
for f in "$FOLD"/*.ir "$WORK/fold/division.ir"; do
  b=$(basename "$f" .ir)
  sed -e "s/^module \"$b\"/module \"fold_$b\"/" "$f" >"$WORK/fold/fold_$b.ir"
  sed -e "s/^module $b\$/module fold_$b/" "${f%.ir}.iyi" >"$WORK/fold/fold_$b.iyi"
done
rm -f "$WORK/fold/division.ir" "$WORK/fold/division.iyi"

echo "== 2. every native_cg fixture, retargeted, is an object or a refusal that names its function and its reason"
mkdir -p "$WORK/x"
: >"$WORK/measured"
fixture_total=0
objects=""
# The fixtures: every native_cg one, retargeted, and the x86_64 twins of the ones whose inline asm is written for
# aarch64 (native_amd64_cg/x86_*.ir, each with its own hosted twin).
for ir in "$FIX"/*.ir "$XFIX"/x86_*.ir "$WORK/fold"/fold_*.ir; do
  [ -f "$ir" ] || continue
  base=$(basename "$ir" .ir)
  fixture_total=$((fixture_total + 1))
  retarget "$ir" "$WORK/x/$base.ir"
  emit "$DRV" "$WORK/x/$base.ir" "$WORK/x/$base.o" "$WORK/x/$base.log"
  case $? in
    0)
      objects="$objects $base"
      printf '%s\tobject\t\n' "$base" >>"$WORK/measured"
      ;;
    1) printf '%s\trefused\t%s\n' "$base" "$(sed -e 's/^native_cg: //' "$WORK/x/$base.log" | tr -d '\r')" >>"$WORK/measured" ;;
    *)
      cat "$WORK/x/$base.log"
      fail "$base: neither an object nor a clean refusal"
      printf '%s\tbroken\t\n' "$base" >>"$WORK/measured"
      ;;
  esac
done
[ "$fixture_total" -gt 0 ] || fail "no codegen fixtures found"
echo "compiled $fixture_total fixtures: $(echo $objects | wc -w | tr -d ' ') objects, $(grep -c "$(printf '\trefused\t')" "$WORK/measured") refusals"

# check_no_target DRV: a module whose triple no native target compiles for is refused by its triple: one line, no
# object, a nonzero exit: x86_64 FreeBSD is one the IR itself refuses. x86_64 Windows and wasm32 are targets of their
# own (bench/native_win64_codegen_exercise.sh and bench/native_wasm_exercise.sh hold them): the module must come out as a
# COFF object, whose first two bytes are the machine 0x8664, and as a WebAssembly one, whose first two are 0x0061, and
# never as the ELF object of an x86_64 Linux module. Returns 0 when all three are so and 1 otherwise.
check_no_target() {
  local drv=$1 triple layout want status bad=0
  while IFS='|' read -r triple layout want; do
    sed -e "s/^target triple = .*/target triple = \"$triple\"/" -e "s/^target datalayout = .*/target datalayout = \"$layout\"/" \
      "$XFIX/no_target.ir" >"$WORK/no_target.ir"
    rm -f "$WORK/no_target.o"
    "$drv" obj "$(native_path "$WORK/no_target.ir")" "$(native_path "$WORK/no_target.o")" >"$WORK/no_target.log" 2>&1
    status=$?
    if [ "$want" = 6486 ] || [ "$want" = 0061 ]; then
      printf '%s: exit %s: an object that begins %s\n' "$triple" "$status" "$(head -c 2 "$WORK/no_target.o" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
      if [ "$status" -ne 0 ] || [ "$(head -c 2 "$WORK/no_target.o" 2>/dev/null | od -An -tx1 | tr -d ' \n')" != "$want" ]; then
        bad=1
      fi
      continue
    fi
    printf '%s: exit %s: %s\n' "$triple" "$status" "$(head -n 1 "$WORK/no_target.log" | tr -d '\r')"
    if [ "$status" -eq 0 ] || [ -e "$WORK/no_target.o" ] || [ "$(wc -l <"$WORK/no_target.log" | tr -d ' ')" != 1 ] \
        || ! grep -qF -- "$want" "$WORK/no_target.log"; then
      bad=1
    fi
  done <<'TRIPLES'
x86_64-pc-windows-msvc|e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128|6486
wasm32-wasi|e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-i128:128-n32:64-S128-ni:1:10:20|0061
x86_64-unknown-freebsd14.0|e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128|x86_64-unknown-freebsd14.0
TRIPLES
  return "$bad"
}
echo "== 2b. a triple no native target compiles for is refused by name, with no object; an x86_64 Windows module is a COFF object, a wasm32 one WebAssembly"
if check_no_target "$DRV" >"$WORK/no_target.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/no_target.check.log"
else
  cat "$WORK/no_target.check.log"
  fail "a module for a triple with no native target was not refused by name with no object, or an x86_64 Windows module is not a COFF object, or a wasm32 one not WebAssembly"
fi

# check_switch_forms DRV: each switch of the jump fixtures takes on x86_64 the form it takes on aarch64. The rule
# is jump_table.iyi's and both selectors read it: seven tables, each with the entry count and the lowest case
# aarch64's has, and two compare chains. The MIR dump names each table. Returns 0 when they agree and 1 otherwise.
check_switch_forms() {
  local drv=$1 pair base fn a x bad=0 tables=0 chains=0
  for pair in jump_dense:dense jump_holes:holes jump_widths:neg8 jump_widths:neg16 jump_widths:far64 jump_widths:neg32 \
      jump_loop:run jump_sparse:sparse jump_sparse:none; do
    base=${pair%%:*}
    fn=${pair##*:}
    if ! "$drv" mir "$(native_path "$FIX/$base.ir")" "$fn" >"$WORK/forms.a.mir" 2>&1 \
        || ! "$drv" mir "$(native_path "$WORK/x/$base.ir")" "$fn" >"$WORK/forms.x.mir" 2>&1; then
      printf '%s/%s: the MIR dump failed\n' "$base" "$fn"
      bad=1
      continue
    fi
    a=$(grep '^jump table' "$WORK/forms.a.mir" | sed -e 's/ targets=.*//')
    x=$(grep '^jump table' "$WORK/forms.x.mir" | sed -e 's/ targets=.*//')
    if [ "$a" != "$x" ]; then
      printf '%s/%s: aarch64 has "%s" and x86_64 has "%s"\n' "$base" "$fn" "${a:-a compare chain}" "${x:-a compare chain}"
      bad=1
    elif [ -n "$x" ] && grep -q 'JmpTable' "$WORK/forms.x.mir"; then
      tables=$((tables + 1))
      printf '%s/%s: %s, as on aarch64\n' "$base" "$fn" "$x"
    elif [ -z "$x" ] && ! grep -q 'JmpTable' "$WORK/forms.x.mir"; then
      chains=$((chains + 1))
      printf '%s/%s: a compare chain, as on aarch64\n' "$base" "$fn"
    else
      printf '%s/%s: the table and the branch through it do not agree\n' "$base" "$fn"
      bad=1
    fi
  done
  [ "$tables" -eq 7 ] && [ "$chains" -eq 2 ] || bad=1
  return "$bad"
}
echo "== 2c. each switch takes the form aarch64 gives it: seven jump tables and two compare chains"
if check_switch_forms "$DRV" >"$WORK/forms.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/forms.check.log"
else
  cat "$WORK/forms.check.log"
  fail "a switch takes another form on x86_64 than on aarch64"
fi

# The tree's own inline asm. compiler/native/asm/inventory.iyi reads every asm(...) expression of the tracked iyi
# sources under the x86_64 Linux flags; each one is given to the selector in a function of its own, with an i64
# for an `r` or named-register operand and a double for an `x` one, naked when its template returns. Every site
# must end as an object: a template the prelude or the runtime gains is assembled, or this fails.
echo "== 2d. every inline asm expression the tree holds for x86_64 Linux is assembled"
ASMTOOL="$WORK/native_asm$EXE"
if ! build_tool "$ASMTOOL" native_asm; then
  tail -n 20 "$WORK/build.$(basename "$ASMTOOL").log"
  fail "the native_asm driver does not build"
elif ! git ls-files 'src/*.iyi' 'src/**/*.iyi' | sort -u | sed -e "s/\$/$(printf '\t')scanned/" >"$WORK/asm.report.tsv" \
    || ! "$ASMTOOL" inventory "$(native_path "$WORK/asm.report.tsv")" >"$WORK/asm.inventory.txt" 2>"$WORK/asm.inventory.err"; then
  tail -n 3 "$WORK/asm.inventory.err"
  fail "the inline asm inventory failed"
else
  mkdir -p "$WORK/sites"
  "$PY" - "$(native_path "$WORK/asm.inventory.txt")" "$(native_path "$DRV")" "$(native_path "$WORK/sites")" <<'PY'
import os
import re
import subprocess
import sys

inventory, driver, work = sys.argv[1:4]
HEAD = ('; iyi-ir 1\nmodule "site"\ntarget triple = "x86_64-unknown-linux-gnu"\n'
        'target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"\n')


def constraints(field):
    found = []
    for item in field.split(" ; "):
        if item.strip():
            quoted = re.match(r'\s*"([^"]*)"', item)
            found.append(quoted.group(1) if quoted else item.strip())
    return found


def kind(constraint):
    return "double" if constraint.lstrip("=") == "x" else "i64"


rows = []
for line in open(inventory, encoding="utf-8"):
    fields = line.rstrip("\n").split("\t")
    if fields[0] == "ROW" and fields[1] == "x86_64-linux-gnu":
        rows.append(fields)
assembled, bad = 0, 0
for n, fields in enumerate(rows):
    site, outs, ins = fields[2], constraints(fields[6]), constraints(fields[7])
    clobbers = [c.strip() for c in fields[8].split(",") if c.strip()]
    text = fields[10].replace("\\n", "\n")
    symbols = set(re.findall(r"([A-Za-z_.][A-Za-z0-9_.]*)\(%rip\)", text))
    symbols |= set(re.findall(r"^\s*(?:call|callq|jmp)\s+([A-Za-z_.][A-Za-z0-9_.]*)\s*$", text, re.M))
    out_types = [kind(c) for c in outs]
    in_types = [out_types[int(c)] if c.isdigit() else kind(c) for c in ins]
    result = "void" if not out_types else out_types[0] if len(out_types) == 1 else "{ " + ", ".join(out_types) + " }"
    escaped = "".join(ch if 32 <= ord(ch) < 127 and ch not in '"\\' else "\\x%02X" % ord(ch) for ch in text)
    args = ", ".join("%s %%a%d" % (t, k) for k, t in enumerate(in_types))
    call = 'call %s (%s) asm sideeffect "%s", "%s"(%s)' % (
        result, ", ".join(in_types), escaped, ",".join(outs + ins + ["~{%s}" % c for c in clobbers]), args)
    module = HEAD + "".join("@%s = external hidden global i8\n" % s for s in sorted(symbols))
    if not outs and not ins and re.search(r"^\s*retq?\s*$", text, re.M):
        module += "define void @site() [naked] {\nentry:\n  %s\n  unreachable\n}\n" % call
    elif result == "void":
        module += "define void @site(%s) {\nentry:\n  %s\n  ret void\n}\n" % (args, call)
    else:
        module += "define %s @site(%s) {\nentry:\n  %%r = %s\n  ret %s %%r\n}\n" % (result, args, call, result)
    ir, obj = os.path.join(work, "site%d.ir" % n), os.path.join(work, "site%d.o" % n)
    with open(ir, "w", encoding="utf-8", newline="\n") as f:
        f.write(module)
    done = subprocess.run([driver, "obj", ir, obj], capture_output=True, text=True)
    if done.returncode == 0 and os.path.exists(obj) and os.path.getsize(obj) > 0:
        assembled += 1
    else:
        bad += 1
        print("  NOT ASSEMBLED: %s: %s" % (site, (done.stdout + done.stderr).strip()[:300]))
print("  %d inline asm expressions for x86_64 Linux: %d assembled" % (len(rows), assembled))
sys.exit(1 if bad or assembled == 0 else 0)
PY
  [ "$?" -eq 0 ] || fail "an inline asm expression of the tree is not assembled for x86_64 Linux"
fi

# check_named_refusals DRV: inputs that used to end the driver in a panic, or in gigabytes of padding and then one,
# are refused by name, for x86_64 Linux and for aarch64 darwin alike: a hexadecimal constant of an integer type (by
# line and column); an asm operand reference and a tie constraint whose number no integer holds; an unnamed local
# written in more digits than any function has values, and one that only starts with a digit; an alignment that
# no Int32 holds (on a global and on a load), and one that is not a power of two; an extractvalue index past any
# integer; and a global aligned to 2^30 and to 2^29 bytes, which no image places. One line, no object, exit 1.
# Returns 0 when every one is so on both targets.
check_named_refusals() {
  local drv=$1 source want target status bad=0
  while IFS='|' read -r source want; do
    for target in x86_64 aarch64; do
      if [ "$target" = x86_64 ]; then
        retarget "$source" "$WORK/named_refusal.ir"
      else
        sed -e 's/^target triple = .*/target triple = "aarch64-apple-darwin"/' \
          -e 's/^target datalayout = .*/target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"/' \
          "$source" >"$WORK/named_refusal.ir"
      fi
      rm -f "$WORK/named_refusal.o"
      "$drv" obj "$(native_path "$WORK/named_refusal.ir")" "$(native_path "$WORK/named_refusal.o")" >"$WORK/named_refusal.log" 2>&1
      status=$?
      printf '%s for %s: exit %s: %s\n' "$(basename "$source")" "$target" "$status" "$(head -n 1 "$WORK/named_refusal.log" | tr -d '\r' | sed -e 's/^native_cg: [^ ]*: //')"
      if [ "$status" -ne 1 ] || [ -e "$WORK/named_refusal.o" ] || [ "$(wc -l <"$WORK/named_refusal.log" | tr -d ' ')" != 1 ] \
          || ! grep -qF -- "$want" "$WORK/named_refusal.log"; then
        bad=1
      fi
    done
  done <<REFUSALS
$REPO/bench/fixtures/ir/reject/hex_integer.ir|line 9: column 12: 0x1122 is a hexadecimal constant, which is the bits of a floating-point value, and i128 is not a floating-point type
$XFIX/asm_huge_index.ir|operand \$1234605616436508552 has no register; there are 2 operands
$XFIX/asm_huge_tie.ir|tied: '99999999999999999999': ties to output 99999999999999999999, and there are 1 outputs
$REPO/bench/fixtures/ir/reject/unnamed_local_huge.ir|line 9: no unnamed value %99999999999999999999 in this function
$REPO/bench/fixtures/ir/reject/unnamed_local_word.ir|line 9: no unnamed value %1abc in this function
$REPO/bench/fixtures/ir/reject/align_huge.ir|line 7: the alignment 4294967296 is not a number from 0 to 2147483647
$REPO/bench/fixtures/ir/reject/align_load_huge.ir|line 9: the alignment 99999999999999999999 is not a number from 0 to 2147483647
$REPO/bench/fixtures/ir/reject/align_not_power.ir|line 7: the alignment 24 is not a power of two
$REPO/bench/fixtures/ir/reject/extractvalue_index_huge.ir|line 9: the extractvalue index 99999999999 is not a number from 0 to 2147483647
$XFIX/align_gigabyte.ir|big: an alignment of 1073741824 bytes is more than a page of the target, which is
$XFIX/align_half_gigabyte.ir|half: an alignment of 536870912 bytes is more than a page of the target, which is
REFUSALS
  return "$bad"
}
echo "== 2e. inputs that used to end in a panic are refused by name on both targets: numbers no integer holds, and alignments nothing places"
if check_named_refusals "$DRV" >"$WORK/named_refusals.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/named_refusals.check.log"
else
  cat "$WORK/named_refusals.check.log"
  fail "an input that used to panic was not refused by name with no object"
fi

# check_segment_refusals DRV: an access through a segment the selector does not lower is refused by name, with one
# line, no object and exit 1. Address space 256 is %gs and 257 is %fs; a load through %fs is the one access that is
# lowered (tls_hosted.ir runs it), and every other instruction that reads or writes through a pointer operand is
# here once at least: a load (plain and atomic), a store (plain and seq_cst, which is an xchg), cmpxchg, atomicrmw
# (the xadd form and the cmpxchg loop), memset, memcpy by its source, memmove by its destination, and the copy of
# a byval argument under each convention. Before the selector asked, each was an access of the pointer's bits as a
# plain address. Returns 0 when every one is refused so and 1 otherwise.
check_segment_refusals() {
  local drv=$1 name want status bad=0
  while IFS='|' read -r name want; do
    rm -f "$WORK/$name.o"
    "$drv" obj "$(native_path "$XFIX/$name.ir")" "$(native_path "$WORK/$name.o")" >"$WORK/$name.log" 2>&1
    status=$?
    printf '%s: exit %s: %s\n' "$name" "$status" "$(head -n 1 "$WORK/$name.log" | tr -d '\r' | sed -e 's/^native_cg: //')"
    if [ "$status" -ne 1 ] || [ -e "$WORK/$name.o" ] || [ "$(wc -l <"$WORK/$name.log" | tr -d ' ')" != 1 ] \
        || [ "$(tr -d '\r' <"$WORK/$name.log")" != "native_cg: $want" ]; then
      bad=1
    fi
  done <<REFUSALS
seg_gs_load|through_gs: a load through a pointer in address space 256 is not lowered for x86_64: 257, which is %fs, is the one that is
seg_gs_load_atomic|through_gs: a load through a pointer in address space 256 is not lowered for x86_64: 257, which is %fs, is the one that is
seg_gs_store|through_gs: a store through a pointer in address space 256 is not lowered for x86_64
seg_gs_store_seq_cst|through_gs: a store through a pointer in address space 256 is not lowered for x86_64
seg_fs_store|through_fs: a store through a pointer in address space 257 is not lowered for x86_64
seg_gs_cmpxchg|through_gs: cmpxchg through a pointer in address space 256 is not lowered for x86_64
seg_fs_cmpxchg|through_fs: cmpxchg through a pointer in address space 257 is not lowered for x86_64
seg_gs_atomicrmw|through_gs: atomicrmw through a pointer in address space 256 is not lowered for x86_64
seg_fs_atomicrmw|through_fs: atomicrmw through a pointer in address space 257 is not lowered for x86_64
seg_gs_memset|through_gs: memset through a pointer in address space 256 is not lowered for x86_64
seg_fs_memcpy|through_fs: memcpy through a pointer in address space 257 is not lowered for x86_64
seg_gs_memmove|through_gs: memmove through a pointer in address space 256 is not lowered for x86_64
seg_gs_byval|through_gs: the copy of a byval argument through a pointer in address space 256 is not lowered for x86_64
seg_fs_byval_internal|through_fs: the copy of a byval argument through a pointer in address space 257 is not lowered for x86_64
REFUSALS
  return "$bad"
}
echo "== 2f. every access through %gs, and every one through %fs but a load, is refused by name"
if check_segment_refusals "$DRV" >"$WORK/segment_refusals.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/segment_refusals.check.log"
else
  cat "$WORK/segment_refusals.check.log"
  fail "an access through a segment that is not lowered was not refused by name with no object"
fi

# check_page_bound DRV: the largest alignment a global, a thread-local or a function may ask for is a page of its
# target, 4096 bytes on x86_64 Linux and 16384 on aarch64 darwin (src/compiler/native/AMD64.md, "Section alignment").
# align_page.ir asks for 4096 in each place and an object is written for both targets; the three
# align_over_page_*.ir ask for 32768, and each is refused by the name of what asks, with the target's page, in one
# line, with no object and exit 1. Returns 0 when all eight are so and 1 otherwise.
check_page_bound() {
  local drv=$1 name target page status bad=0
  for target in x86_64 aarch64; do
    page=4096
    [ "$target" = x86_64 ] || page=16384
    for name in align_page align_over_page_global align_over_page_tls align_over_page_function; do
      if [ "$target" = x86_64 ]; then
        retarget "$XFIX/$name.ir" "$WORK/page_bound.ir"
      else
        sed -e 's/^target triple = .*/target triple = "aarch64-apple-darwin"/' \
          -e 's/^target datalayout = .*/target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"/' \
          "$XFIX/$name.ir" >"$WORK/page_bound.ir"
      fi
      rm -f "$WORK/page_bound.o"
      "$drv" obj "$(native_path "$WORK/page_bound.ir")" "$(native_path "$WORK/page_bound.o")" >"$WORK/page_bound.log" 2>&1
      status=$?
      printf '%s for %s: exit %s: %s\n' "$name" "$target" "$status" "$(head -n 1 "$WORK/page_bound.log" | tr -d '\r' | sed -e 's/^native_cg: //')"
      if [ "$name" = align_page ]; then
        [ "$status" -eq 0 ] && [ -s "$WORK/page_bound.o" ] && [ ! -s "$WORK/page_bound.log" ] || bad=1
      elif [ "$status" -ne 1 ] || [ -e "$WORK/page_bound.o" ] || [ "$(wc -l <"$WORK/page_bound.log" | tr -d ' ')" != 1 ] \
          || [ "$(tr -d '\r' <"$WORK/page_bound.log")" != "native_cg: over: an alignment of 32768 bytes is more than a page of the target, which is $page: an image is loaded on a page boundary, and nothing in it is placed on a larger one" ]; then
        bad=1
      fi
    done
  done
  return "$bad"
}
echo "== 2g. a global, a thread-local or a function aligned past a page of its target is refused by name; a page is placed"
if check_page_bound "$DRV" >"$WORK/page_bound.check.log" 2>&1; then
  sed -e 's/^/  /' "$WORK/page_bound.check.log"
else
  cat "$WORK/page_bound.check.log"
  fail "an alignment past a page was not refused by name with no object, or a page's was not placed"
fi

# The start code and the freestanding runtime of the ELF executable link.
START="$WORK/start_x86_64.o"
RTFREE="$WORK/rt_freestanding.o"
have_elf_link=0
# Set when the ELF executable linker links the native program but not this host's cc-compiled runtime object: the
# run-equal rows are then held to run-equal-libc, and the gate says so.
elf_limited=0
echo "== 3. the Linux start code compiles with the native backend"
if "$LINKER" start "$(native_path "$REPO/src/compiler/native/rt/start_linux_x86_64.ir")" "$(native_path "$START")" >"$WORK/start.log" 2>&1 && [ -s "$START" ]; then
  echo "start code: $(cat "$WORK/start.log")"
  have_elf_link=1
else
  cat "$WORK/start.log"
  fail "the x86_64 start code does not compile with the native backend"
fi

# link_cc OBJ BIN: the object with the stand-in runtime, by cc and libc.
link_cc() {
  cc "$1" "$FIX/rt_stub.c" -o "$2" -lpthread >"$2.link.log" 2>&1
}
# link_elf OBJ BIN: the object with the native start code and the freestanding runtime, by the ELF executable linker.
link_elf() {
  "$LINKER" link "$(native_path "$2")" _start "$(native_path "$START")" "$(native_path "$1")" "$(native_path "$RTFREE")" >"$2.link.log" 2>&1 \
    && chmod +x "$2"
}
# same_run PREFIX REFERENCE: the run recorded at PREFIX has the reference's stdout and status.
same_run() {
  cmp -s "$1.out" "$2.out" && [ "$(cat "$1.status")" = "$(cat "$2.status")" ]
}

if [ "$runs" -eq 1 ]; then
  echo "== 4. each object's program runs equal to the hosted twin: linked by cc, and through the ELF executable linker"
  if [ "$have_elf_link" -eq 1 ] && ! cc -c -O1 -ffreestanding -fno-builtin -fno-stack-protector -fPIE -fno-asynchronous-unwind-tables \
      -fcf-protection=none -fno-tree-loop-distribute-patterns "$XFIX/rt_freestanding.c" -o "$RTFREE" >"$WORK/rtfree.log" 2>&1; then
    cat "$WORK/rtfree.log"
    fail "the freestanding runtime does not compile"
    have_elf_link=0
  fi
  # The linker reads the cc-compiled runtime beside native objects. If it links the libc-free program alone and not
  # with that object beside it, the object is what it does not take, and that is this host's C compiler's doing.
  if [ "$have_elf_link" -eq 1 ] && emit "$DRV" "$XFIX/elf_hello.ir" "$WORK/pre.o" "$WORK/pre.log" \
      && "$LINKER" link "$(native_path "$WORK/pre.alone")" _start "$(native_path "$START")" "$(native_path "$WORK/pre.o")" >"$WORK/pre.alone.log" 2>&1 \
      && ! "$LINKER" link "$(native_path "$WORK/pre.with")" _start "$(native_path "$START")" "$(native_path "$WORK/pre.o")" "$(native_path "$RTFREE")" >"$WORK/pre.with.log" 2>&1; then
    host_limited "the ELF executable linker does not take this host's cc object ($(tail -n 1 "$WORK/pre.with.log")); run-equal rows are held to run-equal-libc here"
    have_elf_link=0
    elf_limited=1
  fi
  : >"$WORK/measured.run"
  while IFS="$(printf '\t')" read -r base state reason; do
    if [ "$state" != object ]; then
      printf '%s\t%s\t%s\n' "$base" "$state" "$reason" >>"$WORK/measured.run"
      continue
    fi
    state=differs
    twin="$FIX/$base.iyi"
    [ -f "$twin" ] || twin="$XFIX/$base.iyi"
    [ -f "$twin" ] || twin="$WORK/fold/$base.iyi"
    if [ ! -f "$twin" ]; then
      fail "$base.ir has no equivalent $base.iyi"
    elif ! "$IYI" build "$(native_path "$twin")" -o "$(native_path "$WORK/x/$base.hosted")" >"$WORK/x/$base.hosted.log" 2>&1; then
      tail -n 5 "$WORK/x/$base.hosted.log"
      fail "$base: the hosted twin does not build"
    elif ! run_program "$WORK/x/$base.hosted" "$WORK/x/$base.hosted"; then
      fail "$base: the hosted twin did not run to its end"
    elif ! link_cc "$WORK/x/$base.o" "$WORK/x/$base.cc"; then
      cat "$WORK/x/$base.cc.link.log"
      fail "$base: the object does not link with cc"
    elif ! run_program "$WORK/x/$base.cc" "$WORK/x/$base.cc"; then
      fail "$base: the cc-linked program did not run to its end"
    elif ! same_run "$WORK/x/$base.cc" "$WORK/x/$base.hosted"; then
      echo "$base: native status $(cat "$WORK/x/$base.cc.status"), hosted status $(cat "$WORK/x/$base.hosted.status")"
      diff "$WORK/x/$base.cc.out" "$WORK/x/$base.hosted.out" | head -n 6
      fail "$base: the program does not run equal to the hosted twin"
    else
      state=run-equal-libc
      # The reference allocator must agree: a second object, the same link, the same run.
      if IYI_NATIVE_REGALLOC=pin "$DRV" obj "$(native_path "$WORK/x/$base.ir")" "$(native_path "$WORK/x/$base.pin.o")" >"$WORK/x/$base.pin.log" 2>&1 \
          && link_cc "$WORK/x/$base.pin.o" "$WORK/x/$base.pin" && run_program "$WORK/x/$base.pin" "$WORK/x/$base.pin" \
          && same_run "$WORK/x/$base.pin" "$WORK/x/$base.hosted"; then
        :
      else
        state=differs
        fail "$base: the program does not run equal under IYI_NATIVE_REGALLOC=pin"
      fi
      if [ "$state" = run-equal-libc ] && [ "$have_elf_link" -eq 1 ] && link_elf "$WORK/x/$base.o" "$WORK/x/$base.elf" \
          && run_program "$WORK/x/$base.elf" "$WORK/x/$base.elf" && same_run "$WORK/x/$base.elf" "$WORK/x/$base.hosted"; then
        state=run-equal
      fi
    fi
    printf '%s\t%s\t\n' "$base" "$state" >>"$WORK/measured.run"
  done <"$WORK/measured"
  mv "$WORK/measured.run" "$WORK/measured"
  echo "run-equal: $(grep -c "$(printf '\trun-equal\t')" "$WORK/measured") through both links, $(grep -c "$(printf '\trun-equal-libc\t')" "$WORK/measured") with cc and libc only"
else
  host_limited "the run-equal comparison of each fixture needs Linux x86_64; its floor row is checked against an emitted object only"
fi

echo "== 5. the floor: each fixture is at its row"
"$PY" - "$(native_path "$WORK/measured")" "$(native_path "$FLOOR")" "$RAISE" "$runs" "$elf_limited" <<'PY'
import sys
from pathlib import Path

measured_path, floor_path, raising, runs = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3] == "1", sys.argv[4] == "1"
elf_limited = sys.argv[5] == "1"
rank = {"refused": 0, "run-equal-libc": 1, "run-equal": 2}
measured = {}
for line in measured_path.read_text(encoding="utf-8").splitlines():
    name, state, reason = line.split("\t")
    measured[name] = (state, reason)
floor = {}
header = []
if floor_path.exists():
    for line in floor_path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            header.append(line)
            continue
        if not line.strip():
            continue
        parts = line.split(" ", 2)
        floor[parts[0]] = (parts[1] if len(parts) > 1 else "", parts[2] if len(parts) > 2 else "")
bad = 0
rows = {}
for name in sorted(set(measured) | set(floor)):
    if name not in measured:
        print(f"  STALE ROW: {name} is in the floor and is not a fixture")
        bad += 1
        continue
    state, reason = measured[name]
    row = floor.get(name)
    rows[name] = row
    if state in ("differs", "broken"):
        print(f"  NOT EQUAL: {name} is an object whose program does not run equal, or neither an object nor a refusal")
        bad += 1
        continue
    if state == "object":
        # This host cannot run the program: the row must not say the fixture is refused.
        if row is None:
            print(f"  NO FLOOR: {name} has no floor row")
            bad += 1
        elif row[0] == "refused":
            print(f"  RAISE THE FLOOR: {name} is an object and its row says refused; raise it on Linux x86_64")
            bad += 1
        continue
    if row is None:
        print(f"  NO FLOOR: {name} is {state} and has no floor row (NATIVE_AMD64_CODEGEN_RAISE=1)")
        rows[name] = (state, reason)
        bad += 0 if raising else 1
    elif row[0] not in rank:
        print(f"  BAD ROW: {name} has the state {row[0]!r}")
        bad += 1
    elif elf_limited and state == "run-equal-libc" and row[0] == "run-equal":
        # The cc object could not be linked here: the row's second link is not measured on this host.
        rows[name] = row
    elif rank[state] < rank[row[0]]:
        print(f"  BELOW FLOOR: {name} is {state}, floor {row[0]}")
        bad += 1
    elif rank[state] > rank[row[0]]:
        print(f"  RAISE THE FLOOR: {name} is {state}, floor {row[0]} (NATIVE_AMD64_CODEGEN_RAISE=1)")
        rows[name] = (state, reason)
        bad += 0 if raising else 1
    elif state == "refused" and reason != row[1]:
        print(f"  REASON CHANGED: {name} is refused with {reason!r}; its row says {row[1]!r} (NATIVE_AMD64_CODEGEN_RAISE=1)")
        rows[name] = (state, reason)
        bad += 0 if raising else 1
if raising and runs:
    out = ["# The native_cg fixtures on x86_64 Linux, exact: <fixture> <state> [<refusal>]. The states, low to high:",
           "# refused (with the refusal the driver prints), run-equal-libc (equal to the hosted twin linked by cc and",
           "# libc) and run-equal (equal through the ELF executable linker with the native start code too).",
           "# A state may only rise. Raise with NATIVE_AMD64_CODEGEN_RAISE=1 bash bench/native_amd64_codegen_exercise.sh"]
    for name in sorted(rows):
        state, reason = rows[name]
        out.append(f"{name} {state}" + (f" {reason}" if reason else ""))
    floor_path.write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"  floor written: {len(rows)} rows")
counts = {}
for state, _ in measured.values():
    counts[state] = counts.get(state, 0) + 1
print("  " + ", ".join(f"{counts[s]} {s}" for s in sorted(counts)))
sys.exit(1 if bad else 0)
PY
[ "$?" -eq 0 ] || fail "the fixtures are not at their floor rows"

# check_twin DRV NAME REFERENCE [extra C files]: NAME.ir, compiled by DRV and linked by cc with the extra files, prints
# what the C reference printed. Returns 0 for a match, 1 for a mismatch and 124 when it could not be measured.
check_twin() {
  local drv=$1 name=$2 reference=$3
  shift 3
  rm -f "$WORK/t.$name.o" "$WORK/t.$name.bin"
  if ! "$drv" obj "$(native_path "$XFIX/$name.ir")" "$(native_path "$WORK/t.$name.o")" >"$WORK/t.$name.log" 2>&1 || [ ! -s "$WORK/t.$name.o" ]; then
    cat "$WORK/t.$name.log"
    return 124
  fi
  if ! cc -O2 "$WORK/t.$name.o" "$@" -o "$WORK/t.$name.bin" >"$WORK/t.$name.link.log" 2>&1; then
    cat "$WORK/t.$name.link.log"
    return 124
  fi
  run_program "$WORK/t.$name.bin" "$WORK/t.$name"
  [ "$?" -ne 2 ] || return 124
  printf '%s status %s, reference status %s\n' "$name" "$(cat "$WORK/t.$name.status")" "$(cat "$reference.status")"
  diff "$WORK/t.$name.out" "$reference.out" | head -n 8
  same_run "$WORK/t.$name" "$reference"
}
check_abi() { check_twin "$1" abi "$WORK/abi_twin" "$XFIX/abi_c.c"; }
check_hazards() { check_twin "$1" hazards "$WORK/hazards_twin"; }
# check_shared DRV: hazards.ir's shared_element: the elements its swap reads and writes are named by each access, so
# the one lea of the function is that of the pointer a call reads.
check_shared() {
  check_twin "$1" hazards "$WORK/hazards_twin" >/dev/null || return $?
  [ "$(objdump -d --no-show-raw-insn "$WORK/t.hazards.o" | awk '/<shared_element>:/ { p = 1; next } p && /^$/ { exit } p && /\tlea/' | wc -l)" -eq 1 ]
}
# check_tls_element DRV: hazards.ir's tls_element and tls_constant: the thread pointer is read once, where the element's
# address is made, and not again by the store past the call.
check_tls_element() {
  check_twin "$1" hazards "$WORK/hazards_twin" >/dev/null || return $?
  local element
  for element in tls_element tls_constant; do
    [ "$(objdump -d --no-show-raw-insn "$WORK/t.hazards.o" | awk "/<$element>:/"' { p = 1; next } p && /^$/ { exit } p && /%fs:/' | wc -l)" -eq 1 ] || return 1
  done
}
check_wide_move() { check_twin "$1" wide_move "$WORK/wide_move_twin" "$XFIX/wide_move_c.c" "$FIX/rt_stub.c"; }
check_wide_abi() { check_twin "$1" wide_abi "$WORK/wide_abi_twin" "$XFIX/wide_abi_c.c"; }
check_atomic() { check_twin "$1" atomic "$WORK/atomic_twin" "$XFIX/atomic_c.c" -lpthread; }
check_tls_abi() { check_twin "$1" tls_abi "$WORK/tls_abi_twin" "$XFIX/tls_abi_c.c" -lpthread; }
check_wide_ops() { check_twin "$1" wide_ops "$WORK/wide_ops_twin" "$XFIX/wide_ops_c.c" "$FIX/rt_stub.c" -lpthread; }
# check_partial_write DRV: in the code of partial_write.ir an instruction that writes the low part of an xmm register finds the
# register cleared, or reads it. Else it waits for what wrote the register last, which no result tells.
check_partial_write() {
  local drv=$1
  [ -n "${disassembler:-}" ] || return 124
  rm -f "$WORK/s.partial.o"
  if ! "$drv" obj "$(native_path "$XFIX/partial_write.ir")" "$(native_path "$WORK/s.partial.o")" >"$WORK/s.partial.log" 2>&1 || [ ! -s "$WORK/s.partial.o" ]; then
    cat "$WORK/s.partial.log"
    return 124
  fi
  "$disassembler" -d "$WORK/s.partial.o" >"$WORK/s.partial.txt" 2>"$WORK/s.partial.err" || return 124
  "$PY" - "$(native_path "$WORK/s.partial.txt")" <<'PY'
import re
import sys

seen, wrong, before = 0, 0, ""
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    found = re.search(r"\b(cvtsi2s[sd][lq]?|sqrts[sd]|cvtsd2ss|cvtss2sd|roundsd)\s+(?:\$\S+,\s*)?(\S+),\s*%(xmm\d+)", line)
    if found:
        seen += 1
        reads = found[2] == f"%{found[3]}"
        if reads == bool(re.search(rf"\bxorps\s+%{found[3]},\s*%{found[3]}\b", before)):
            print("cleared though it is read:" if reads else "not cleared ahead:", " ".join(line.split()))
            wrong += 1
    before = line
if seen < 13:
    print(f"{seen} such instructions, not 13")
    sys.exit(124)
print(f"{seen} partial writes, {wrong} of a register that was not cleared")
sys.exit(1 if wrong else 0)
PY
}

# check_trap_after_call DRV: in the code of trap_after_call.ir a ud2 follows a call only where nothing of the function does, and
# an unreachable block no call ends keeps its own, as llvm.trap keeps its.
check_trap_after_call() {
  local drv=$1
  [ -n "${disassembler:-}" ] || return 124
  rm -f "$WORK/s.trap.o"
  if ! "$drv" obj "$(native_path "$XFIX/trap_after_call.ir")" "$(native_path "$WORK/s.trap.o")" >"$WORK/s.trap.log" 2>&1 || [ ! -s "$WORK/s.trap.o" ]; then
    cat "$WORK/s.trap.log"
    return 124
  fi
  "$disassembler" -d "$WORK/s.trap.o" >"$WORK/s.trap.txt" 2>"$WORK/s.trap.err" || return 124
  "$PY" - "$(native_path "$WORK/s.trap.txt")" <<'PY'
import re
import sys

functions, name = {}, ""
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    head = re.match(r"^[0-9a-f]+ <(\w+)>:", line)
    if head:
        name = head[1]
        functions[name] = []
        continue
    found = re.search(r"\t(ud2|call|ret|nop|add)\w*\b", line)
    if name and found:
        functions[name].append(found[1])
if not {"guarded", "last", "chosen", "trapping"} <= functions.keys():
    sys.exit(124)
traps = {name: code.count("ud2") for name, code in functions.items()}
print(f"ud2: {traps['guarded']} in guarded, {traps['last']} in last, {traps['chosen']} in chosen, {traps['trapping']} in trapping")
sys.exit(0 if traps == {"guarded": 0, "last": 1, "chosen": 1, "trapping": 2} else 1)
PY
}

# check_quiet_asm DRV: a float that lives over an asm statement goes to the frame where the statement touches memory or has an effect of its
# own, and stays in its register where it writes its output alone.
check_quiet_asm() {
  local drv=$1 fn want got rc=0
  for fn in quiet:0 loud:1 effect:1; do
    want=${fn#*:} fn=${fn%:*}
    "$drv" mir "$(native_path "$XFIX/quiet_asm.ir")" "$fn" >"$WORK/s.quiet.txt" 2>&1 && grep -q "^function $fn" "$WORK/s.quiet.txt" || { cat "$WORK/s.quiet.txt"; return 124; }
    got=$(grep -c 'StoreFrame' "$WORK/s.quiet.txt")
    echo "$fn: $got stores into the frame"
    [ $((got > 0)) -eq "$want" ] || rc=1
  done
  return "$rc"
}

# check_float_places DRV: zero is made in its register, a field of a global is read by its name, what lies outside it through its address.
check_float_places() {
  local drv=$1 fn want rc=0
  for fn in zero:ClearF inside:LoadSym beyond:LeaSym; do
    want=${fn#*:} fn=${fn%:*}
    "$drv" mir "$(native_path "$XFIX/float_places.ir")" "$fn" >"$WORK/s.places.txt" 2>&1 && grep -q "^function $fn" "$WORK/s.places.txt" || { cat "$WORK/s.places.txt"; return 124; }
    grep -q "^  $want/" "$WORK/s.places.txt" || { echo "$fn has no $want"; rc=1; }
  done
  return "$rc"
}

# check_atomic_shape DRV: the disassembly of atomic.ir, compiled by DRV, has the instructions its text asks for:
# a lock cmpxchg for each cmpxchg and each atomicrmw with no instruction of its own, a lock xadd for each add and
# sub, an xchg for each exchange and each seq_cst store, an mfence for each seq_cst fence, and no cmpxchg or xadd
# without the lock prefix. A lost update cannot be made to happen on demand; the instruction can be read.
check_atomic_shape() {
  local drv=$1
  [ -n "${disassembler:-}" ] || return 124
  rm -f "$WORK/s.atomic.o"
  if ! "$drv" obj "$(native_path "$XFIX/atomic.ir")" "$(native_path "$WORK/s.atomic.o")" >"$WORK/s.atomic.log" 2>&1 || [ ! -s "$WORK/s.atomic.o" ]; then
    cat "$WORK/s.atomic.log"
    return 124
  fi
  "$disassembler" -d "$WORK/s.atomic.o" >"$WORK/s.atomic.txt" 2>"$WORK/s.atomic.err" || return 124
  "$PY" - "$(native_path "$XFIX/atomic.ir")" "$(native_path "$WORK/s.atomic.txt")" <<'PY'
import re
import sys

ir = open(sys.argv[1], encoding="utf-8").read()
asm = open(sys.argv[2], encoding="utf-8", errors="replace").read()
# llvm-objdump prints the prefix on a line of its own: join it to the instruction it locks, as GNU objdump prints it.
asm = re.sub(r"\block[ \t]*\n[^\n]*?\t(?=[a-z])", "lock ", asm)
loops = len(re.findall(r"= atomicrmw (?:and|or|xor|nand|max|min|umax|umin) ", ir))
want = {
    "lock cmpxchg": len(re.findall(r"= cmpxchg\b", ir)) + loops,
    "lock xadd": len(re.findall(r"= atomicrmw (?:add|sub) ", ir)),
    "xchg": len(re.findall(r"= atomicrmw xchg ", ir)) + len(re.findall(r"^\s*store .* atomic seq_cst$", ir, re.M)),
    "mfence": len(re.findall(r"^\s*fence seq_cst$", ir, re.M)),
}
got = {
    "lock cmpxchg": len(re.findall(r"\block\s+cmpxchg", asm)),
    "lock xadd": len(re.findall(r"\block\s+xadd", asm)),
    "xchg": len(re.findall(r"(?<![a-z])xchg", asm)),
    "mfence": len(re.findall(r"\bmfence\b", asm)),
}
unlocked = len(re.findall(r"(?<![a-z])(?:cmpxchg|xadd)", asm)) - got["lock cmpxchg"] - got["lock xadd"]
bad = unlocked != 0 or min(want.values()) == 0
for name in want:
    print(f"{name}: {got[name]} in the object, {want[name]} asked for")
    bad = bad or got[name] != want[name]
print(f"cmpxchg or xadd without the lock prefix: {unlocked}")
sys.exit(1 if bad else 0)
PY
}
# check_fixture DRV BASE: the fixture, compiled by DRV and linked by cc, runs equal to the hosted twin of step 4.
check_fixture() {
  local drv=$1 base=$2
  [ -f "$WORK/x/$base.hosted.out" ] && [ -f "$WORK/x/$base.hosted.status" ] || return 124
  rm -f "$WORK/m.$base.o" "$WORK/m.$base.bin"
  if ! "$drv" obj "$(native_path "$WORK/x/$base.ir")" "$(native_path "$WORK/m.$base.o")" >"$WORK/m.$base.log" 2>&1 || [ ! -s "$WORK/m.$base.o" ]; then
    cat "$WORK/m.$base.log"
    return 124
  fi
  link_cc "$WORK/m.$base.o" "$WORK/m.$base.bin" || { cat "$WORK/m.$base.bin.link.log"; return 124; }
  run_program "$WORK/m.$base.bin" "$WORK/m.$base"
  [ "$?" -ne 2 ] || return 124
  printf '%s status %s, hosted status %s\n' "$base" "$(cat "$WORK/m.$base.status")" "$(cat "$WORK/x/$base.hosted.status")"
  diff "$WORK/m.$base.out" "$WORK/x/$base.hosted.out" | head -n 8
  same_run "$WORK/m.$base" "$WORK/x/$base.hosted"
}
check_arith() { check_fixture "$1" arith; }
check_overflow_order() { check_fixture "$1" x86_overflow_order; }
# check_folds DRV NAME...: each fold fixture (fold_<name>), compiled by DRV, runs as the hosted twin does. Returns the
# first mismatch's status.
check_folds() {
  local drv=$1 name rc
  shift
  for name in "$@"; do
    check_fixture "$drv" "fold_$name"
    rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done
  return 0
}
check_fold_all() { check_folds "$1" branches deferred immediates indexed memory narrow overflow select unsigned_shift division mulacc; }
check_narrow_call() { check_fixture "$1" narrow_call; }
check_iyiresult() { check_fixture "$1" iyiresult; }
check_wide() { check_fixture "$1" wide; }
check_atomics() { check_fixture "$1" atomics; }
check_tls_two() { check_fixture "$1" tls_two; }
check_jump_dense() { check_fixture "$1" jump_dense; }
check_jump_widths() { check_fixture "$1" jump_widths; }
check_asm_rt() { check_twin "$1" asm_rt "$WORK/asm_rt_twin"; }
# check_asm_rt_pin DRV: check_asm_rt under the reference allocator, for a mutant only pin shows.
check_asm_rt_pin() { IYI_NATIVE_REGALLOC=pin check_asm_rt "$1"; }
check_fpint() { check_twin "$1" fpint "$WORK/fpint_twin" -lm; }
# elf_equal NAME REFERENCE: the object check_twin left for NAME, linked by the ELF executable linker with the native
# start code and the freestanding runtime, prints what the reference printed too. Returns as a detector does.
elf_equal() {
  local name=$1 reference=$2
  [ "$have_elf_link" -eq 1 ] || return 0
  if ! "$LINKER" link "$(native_path "$WORK/t.$name.elf")" _start "$(native_path "$START")" "$(native_path "$WORK/t.$name.o")" "$(native_path "$RTFREE")" >"$WORK/t.$name.elf.log" 2>&1; then
    cat "$WORK/t.$name.elf.log"
    return 124
  fi
  chmod +x "$WORK/t.$name.elf"
  run_program "$WORK/t.$name.elf" "$WORK/t.$name.elf"
  [ "$?" -ne 2 ] || return 124
  diff "$WORK/t.$name.elf.out" "$reference.out" | head -n 4
  same_run "$WORK/t.$name.elf" "$reference"
}
check_wide_init() { check_twin "$1" wide_init "$WORK/wide_init_twin" && elf_equal wide_init "$WORK/wide_init_twin"; }
# check_tls_hosted DRV: the thread-local forms the hosted front end writes for x86_64 Linux (the asm `@TPOFF` read
# and the loads through %fs) print what the C twin prints, through cc and through the ELF executable linker; and the
# object does not carry the function the module declares and never uses as an undefined symbol, which a link with
# no libc could not resolve.
check_tls_hosted() {
  local drv=$1
  rm -f "$WORK/t.tls_hosted.sym.o"
  if ! "$drv" obj "$(native_path "$XFIX/tls_hosted.ir")" "$(native_path "$WORK/t.tls_hosted.sym.o")" >"$WORK/t.tls_hosted.sym.log" 2>&1 || [ ! -s "$WORK/t.tls_hosted.sym.o" ]; then
    cat "$WORK/t.tls_hosted.sym.log"
    return 124
  fi
  readelf -sW "$WORK/t.tls_hosted.sym.o" >"$WORK/t.tls_hosted.symbols" 2>&1 || return 124
  grep -q ' main$' "$WORK/t.tls_hosted.symbols" || return 124
  if grep ' never_called$' "$WORK/t.tls_hosted.symbols"; then
    echo "tls_hosted: the object carries never_called, which nothing in it uses, as an undefined symbol"
    return 1
  fi
  check_twin "$drv" tls_hosted "$WORK/tls_hosted_twin" && elf_equal tls_hosted "$WORK/tls_hosted_twin"
}
# The alignment an executable's PT_TLS segment states.
tls_segment_align() { readelf -lW "$1" 2>/dev/null | awk '$1 == "TLS" { print $NF }'; }
# check_tls_align DRV: tls_align and tls_data print what their C twins print, through cc and through the ELF
# executable linker, on the first thread and on started ones, and each executable states the PT_TLS alignment cc's
# states for the twin: the block of every thread is aligned by that field.
check_tls_align() {
  local drv=$1 name status want
  for name in tls_align tls_data; do
    check_twin "$drv" "$name" "$WORK/${name}_twin" "$FIX/rt_stub.c" -lpthread
    status=$?
    [ "$status" -eq 0 ] || return "$status"
    elf_equal "$name" "$WORK/${name}_twin"
    status=$?
    [ "$status" -eq 0 ] || return "$status"
    want=$(tls_segment_align "$WORK/${name}_twin.bin")
    [ -n "$want" ] || return 124
    printf '%s: PT_TLS alignment %s by cc, %s for the twin\n' "$name" "$(tls_segment_align "$WORK/t.$name.bin")" "$want"
    [ "$(tls_segment_align "$WORK/t.$name.bin")" = "$want" ] || return 1
    if [ "$have_elf_link" -eq 1 ]; then
      printf '%s: PT_TLS alignment %s by the ELF executable linker\n' "$name" "$(tls_segment_align "$WORK/t.$name.elf")"
      [ "$(tls_segment_align "$WORK/t.$name.elf")" = "$want" ] || return 1
    fi
  done
}
# check_link_align DRV: link_align_a.ir and link_align_b.ir, compiled by DRV and linked by the ELF executable linker
# ($LINKER) with the native start code: a byte and then a word aligned to 64 in each of .data, .rodata, .bss,
# .tdata and .tbss, and two functions aligned to 64 after main in .text. link_align_b.o's .text states 64. The
# program exits 0 when it finds its five words and two functions on their boundaries, and the executable says the
# same: its symbol table, every allocated section's address against the alignment its header states (.eh_frame's
# too, which follows a .rodata that ends off any boundary), and a PT_TLS segment on its alignment whose size in
# memory is a multiple of it, as the start code takes it. Returns as a detector does.
check_link_align() {
  local drv=$1 part name value tls memsz stated bad=0 seen=0
  [ -s "$START" ] || return 124
  for part in a b; do
    rm -f "$WORK/link_align_$part.o"
    if ! "$drv" obj "$(native_path "$XFIX/link_align_$part.ir")" "$(native_path "$WORK/link_align_$part.o")" >"$WORK/link_align_$part.log" 2>&1 \
        || [ ! -s "$WORK/link_align_$part.o" ]; then
      cat "$WORK/link_align_$part.log"
      return 124
    fi
  done
  rm -f "$WORK/link_align.elf"
  if ! "$LINKER" link "$(native_path "$WORK/link_align.elf")" _start "$(native_path "$START")" "$(native_path "$WORK/link_align_a.o")" \
      "$(native_path "$WORK/link_align_b.o")" >"$WORK/link_align.link.log" 2>&1; then
    cat "$WORK/link_align.link.log"
    return 124
  fi
  chmod +x "$WORK/link_align.elf"
  stated=$(readelf -SW "$WORK/link_align_b.o" 2>/dev/null | sed -e 's/^ *\[ *[0-9]*\] *//' | awk '$1 == ".text" { print $NF }')
  [ -n "$stated" ] || return 124
  printf 'link_align_b.o: .text states %s\n' "$stated"
  [ "$stated" = 64 ] || bad=1
  readelf -sW "$WORK/link_align.elf" >"$WORK/link_align.symbols" 2>/dev/null || return 124
  readelf -SW "$WORK/link_align.elf" 2>/dev/null | sed -e 's/^ *\[ *[0-9]*\] *//' \
    | awk 'NF == 10 && $7 ~ /A/ { print $1, $3, $10 }' >"$WORK/link_align.sections"
  [ "$(wc -l <"$WORK/link_align.sections" | tr -d ' ')" -ge 9 ] || return 124
  while read -r name value stated; do
    printf 'section %s: 0x%s, states %s\n' "$name" "$value" "$stated"
    [ "$stated" -gt 0 ] && [ $((16#$value % stated)) -eq 0 ] || bad=1
  done <"$WORK/link_align.sections"
  tls=$(readelf -lW "$WORK/link_align.elf" 2>/dev/null | awk '$1 == "TLS" { print $3 }')
  memsz=$(readelf -lW "$WORK/link_align.elf" 2>/dev/null | awk '$1 == "TLS" { print $6 }')
  [ -n "$tls" ] && [ -n "$memsz" ] || return 124
  printf 'PT_TLS at %s, %s bytes in memory\n' "$tls" "$memsz"
  [ $((tls % 64)) -eq 0 ] && [ $((memsz % 64)) -eq 0 ] || bad=1
  for name in b_data b_ro b_bss b_tdata b_tbss b_fn b_fn2; do
    value=$(awk -v name="$name" '$8 == name { print $2 }' "$WORK/link_align.symbols")
    [ -n "$value" ] || return 124
    seen=$((seen + 1))
    printf '%s at 0x%s\n' "$name" "$value"
    [ $((16#$value % 64)) -eq 0 ] || bad=1
  done
  run_program "$WORK/link_align.elf" "$WORK/link_align"
  [ "$?" -ne 2 ] || return 124
  printf 'the program exits %s\n' "$(cat "$WORK/link_align.status")"
  [ "$(cat "$WORK/link_align.status")" = 0 ] || bad=1
  return "$bad"
}
# check_libc_subset DRV: the C subset of an x86_64 Linux program (compiler/native/rt/libc_linux_x86_64.ir).
# libc_subset calls each of its functions, and libc_own defines putchar itself and
# takes exit and malloc: each, linked through the ELF executable linker with the subset (`link_elf link-c`), prints
# and exits as the same object linked by cc with glibc. libc_other calls getppid, which the subset does not have,
# and that link is refused by the symbol's name with nothing written. libc_alloc_own defines malloc and calls realloc,
# and that link is refused naming both: the subset's allocator functions come as one member.
check_libc_subset() {
  local drv=$1 name
  [ -s "$START" ] && [ -s "$RTFREE" ] || return 124
  for name in libc_subset libc_own libc_other libc_alloc_own; do
    rm -f "$WORK/t.$name.o" "$WORK/t.$name.elf"
    if ! "$drv" obj "$(native_path "$XFIX/$name.ir")" "$(native_path "$WORK/t.$name.o")" >"$WORK/t.$name.log" 2>&1 || [ ! -s "$WORK/t.$name.o" ]; then
      cat "$WORK/t.$name.log"
      return 124
    fi
  done
  for name in libc_subset libc_own; do
    if ! cc "$WORK/t.$name.o" -o "$WORK/t.$name.cc" >"$WORK/t.$name.cc.link.log" 2>&1; then
      cat "$WORK/t.$name.cc.link.log"
      return 124
    fi
    run_program "$WORK/t.$name.cc" "$WORK/t.$name.cc"
    [ "$?" -eq 0 ] || return 124
    if ! "$LINKER" link-c "$(native_path "$WORK/t.$name.elf")" _start "$(native_path "$START")" "$(native_path "$WORK/t.$name.o")" \
        "$(native_path "$RTFREE")" >"$WORK/t.$name.elf.link.log" 2>&1; then
      echo "$name: the link with the C subset fails: $(grep -m 1 'link of ' "$WORK/t.$name.elf.link.log" || tail -n 1 "$WORK/t.$name.elf.link.log")"
      # The subset's IR itself failing to parse, verify or compile is no detection: the mutant broke the text.
      grep -q 'the C subset: ' "$WORK/t.$name.elf.link.log" && return 124
      return 1
    fi
    chmod +x "$WORK/t.$name.elf"
    run_program "$WORK/t.$name.elf" "$WORK/t.$name.elf"
    [ "$?" -ne 2 ] || return 124
    printf '%s status %s, with cc and glibc %s\n' "$name" "$(cat "$WORK/t.$name.elf.status")" "$(cat "$WORK/t.$name.cc.status")"
    diff "$WORK/t.$name.elf.out" "$WORK/t.$name.cc.out" | head -n 8
    same_run "$WORK/t.$name.elf" "$WORK/t.$name.cc" || return 1
  done
  if "$LINKER" link-c "$(native_path "$WORK/t.libc_other.elf")" _start "$(native_path "$START")" "$(native_path "$WORK/t.libc_other.o")" \
      "$(native_path "$RTFREE")" >"$WORK/t.libc_other.elf.link.log" 2>&1; then
    echo "libc_other: linked, though getppid is not in the C subset"
    return 1
  fi
  if ! grep -q 'undefined symbol getppid, referenced from object ' "$WORK/t.libc_other.elf.link.log" || [ -e "$WORK/t.libc_other.elf" ]; then
    echo "libc_other: the refusal does not name getppid, or an executable was written: $(grep -m 1 'link of ' "$WORK/t.libc_other.elf.link.log" || tail -n 1 "$WORK/t.libc_other.elf.link.log")"
    return 1
  fi
  echo "libc_other: refused, undefined symbol getppid"
  if "$LINKER" link-c "$(native_path "$WORK/t.libc_alloc_own.elf")" _start "$(native_path "$START")" "$(native_path "$WORK/t.libc_alloc_own.o")" \
      "$(native_path "$RTFREE")" >"$WORK/t.libc_alloc_own.elf.link.log" 2>&1; then
    echo "libc_alloc_own: linked, though it defines malloc and takes realloc from the C subset"
    return 1
  fi
  if ! grep -q 'the program defines malloc and calls realloc from the C subset' "$WORK/t.libc_alloc_own.elf.link.log" || [ -e "$WORK/t.libc_alloc_own.elf" ]; then
    echo "libc_alloc_own: the refusal does not name malloc and realloc, or an executable was written: $(grep -m 1 'link of ' "$WORK/t.libc_alloc_own.elf.link.log" || tail -n 1 "$WORK/t.libc_alloc_own.elf.link.log")"
    return 1
  fi
  echo "libc_alloc_own: refused, malloc defined and realloc taken"
}
# check_dead_constants DRV: a constant only this object can name is written where something reaches it and nowhere
# else. dead_constants.ir's object holds @direct, @through, @behind and @shared, holds neither @dead nor
# @dead_behind, and linked with cc prints "reached" twice and exits 7.
check_dead_constants() {
  local drv=$1 name
  rm -f "$WORK/t.dead.o" "$WORK/t.dead.cc"
  if ! "$drv" obj "$(native_path "$XFIX/dead_constants.ir")" "$(native_path "$WORK/t.dead.o")" >"$WORK/t.dead.log" 2>&1 || [ ! -s "$WORK/t.dead.o" ]; then
    cat "$WORK/t.dead.log"
    return 1
  fi
  nm "$WORK/t.dead.o" | awk '{ print $NF }' >"$WORK/t.dead.names"
  for name in direct through behind shared; do
    grep -qx "$name" "$WORK/t.dead.names" || { echo "dead_constants: @$name, which is reached, is not in the object"; return 1; }
  done
  for name in dead dead_behind; do
    ! grep -qx "$name" "$WORK/t.dead.names" || { echo "dead_constants: @$name, which nothing reaches, is in the object"; return 1; }
  done
  if ! cc "$WORK/t.dead.o" -o "$WORK/t.dead.cc" >"$WORK/t.dead.link.log" 2>&1; then
    echo "dead_constants: the link fails: $(grep -m 1 'undefined reference' "$WORK/t.dead.link.log")"
    return 1
  fi
  run_program "$WORK/t.dead.cc" "$WORK/t.dead.cc"
  [ "$?" -ne 2 ] || return 124
  if [ "$(cat "$WORK/t.dead.cc.status")" != 7 ] || [ "$(cat "$WORK/t.dead.cc.out")" != "$(printf 'reached\nreached')" ]; then
    echo "dead_constants: status $(cat "$WORK/t.dead.cc.status") and $(head -n 3 "$WORK/t.dead.cc.out"), not 7 and reached twice"
    return 1
  fi
  echo "dead_constants: the four reached constants are written, the two others are not"
}
check_x86_asm_explicit() { check_fixture "$1" x86_asm_explicit; }
check_x86_narrow_asm() { check_fixture "$1" x86_narrow_asm; }
check_x86_asm_clobber() { check_fixture "$1" x86_asm_clobber; }

if [ "$runs" -eq 1 ]; then
  echo "== 6. a program with no libc: native start code, native program, the ELF executable linker"
  if [ "$have_elf_link" -eq 1 ] && emit "$DRV" "$XFIX/elf_hello.ir" "$WORK/elf_hello.o" "$WORK/elf_hello.log" \
      && "$LINKER" link "$(native_path "$WORK/elf_hello")" _start "$(native_path "$START")" "$(native_path "$WORK/elf_hello.o")" >"$WORK/elf_hello.link.log" 2>&1 \
      && chmod +x "$WORK/elf_hello" && run_program "$WORK/elf_hello" "$WORK/elf_hello" \
      && cmp -s "$WORK/elf_hello.out" "$XFIX/elf_hello.expected" && [ "$(cat "$WORK/elf_hello.status")" = 7 ] && [ ! -s "$WORK/elf_hello.err" ]; then
    echo "elf_hello through the ELF executable linker: exit 7 and the expected lines"
  else
    cat "$WORK/elf_hello.log" "$WORK/elf_hello.link.log" 2>/dev/null
    fail "elf_hello does not run through the ELF executable linker with the native start code"
  fi
  if cc "$WORK/elf_hello.o" -o "$WORK/elf_hello.cc" >"$WORK/elf_hello.cc.log" 2>&1 && run_program "$WORK/elf_hello.cc" "$WORK/elf_hello.cc" \
      && cmp -s "$WORK/elf_hello.cc.out" "$XFIX/elf_hello.expected" && [ "$(cat "$WORK/elf_hello.cc.status")" = 7 ]; then
    echo "elf_hello linked by cc: exit 7 and the expected lines"
  else
    fail "elf_hello does not run linked by cc"
  fi

  echo "== 7. System V against cc: the conformance fixtures and the hazard fixture print what their C twins print"
  if cc -O2 "$XFIX/abi_twin.c" "$XFIX/abi_c.c" -o "$WORK/abi_twin.bin" >"$WORK/abi_twin.log" 2>&1 \
      && run_program "$WORK/abi_twin.bin" "$WORK/abi_twin" && [ "$(cat "$WORK/abi_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/wide_abi_twin.c" "$XFIX/wide_abi_c.c" -o "$WORK/wide_abi_twin.bin" >"$WORK/wide_abi_twin.log" 2>&1 \
      && run_program "$WORK/wide_abi_twin.bin" "$WORK/wide_abi_twin" && [ "$(cat "$WORK/wide_abi_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/atomic_twin.c" "$XFIX/atomic_c.c" -lpthread -o "$WORK/atomic_twin.bin" >"$WORK/atomic_twin.log" 2>&1 \
      && run_program "$WORK/atomic_twin.bin" "$WORK/atomic_twin" && [ "$(cat "$WORK/atomic_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/tls_abi_twin.c" "$XFIX/tls_abi_c.c" -lpthread -o "$WORK/tls_abi_twin.bin" >"$WORK/tls_abi_twin.log" 2>&1 \
      && run_program "$WORK/tls_abi_twin.bin" "$WORK/tls_abi_twin" && [ "$(cat "$WORK/tls_abi_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/wide_ops_twin.c" "$XFIX/wide_ops_c.c" "$FIX/rt_stub.c" -lpthread -o "$WORK/wide_ops_twin.bin" >"$WORK/wide_ops_twin.log" 2>&1 \
      && run_program "$WORK/wide_ops_twin.bin" "$WORK/wide_ops_twin" && [ "$(cat "$WORK/wide_ops_twin.status")" = 0 ] \
      && cc -O1 "$XFIX/asm_rt_twin.c" -o "$WORK/asm_rt_twin.bin" >"$WORK/asm_rt_twin.log" 2>&1 \
      && run_program "$WORK/asm_rt_twin.bin" "$WORK/asm_rt_twin" && [ "$(cat "$WORK/asm_rt_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/fpint_twin.c" -lm -o "$WORK/fpint_twin.bin" >"$WORK/fpint_twin.log" 2>&1 \
      && run_program "$WORK/fpint_twin.bin" "$WORK/fpint_twin" && [ "$(cat "$WORK/fpint_twin.status")" = 0 ] \
      && cc -O1 -fwrapv "$XFIX/hazards_twin.c" -o "$WORK/hazards_twin.bin" >"$WORK/hazards_twin.log" 2>&1 \
      && run_program "$WORK/hazards_twin.bin" "$WORK/hazards_twin" && [ "$(cat "$WORK/hazards_twin.status")" = 0 ] \
      && cc -O1 "$XFIX/wide_move_twin.c" "$XFIX/wide_move_c.c" -o "$WORK/wide_move_twin.bin" >"$WORK/wide_move_twin.log" 2>&1 \
      && run_program "$WORK/wide_move_twin.bin" "$WORK/wide_move_twin" && [ "$(cat "$WORK/wide_move_twin.status")" = 0 ]; then
    for allocator in linear pin; do
      for check in check_abi check_wide_abi check_wide_ops check_atomic check_tls_abi check_asm_rt check_fpint check_hazards check_wide_move; do
        if IYI_NATIVE_REGALLOC=$allocator "$check" "$DRV" >"$WORK/$check.$allocator.log" 2>&1; then
          echo "$check under $allocator: $(wc -l <"$WORK/${check#check_}_twin.out" | tr -d ' ') lines equal"
        else
          cat "$WORK/$check.$allocator.log"
          fail "$check under $allocator"
        fi
      done
    done
  else
    cat "$WORK/abi_twin.log" "$WORK/wide_abi_twin.log" "$WORK/wide_ops_twin.log" "$WORK/atomic_twin.log" "$WORK/tls_abi_twin.log" "$WORK/hazards_twin.log" "$WORK/wide_move_twin.log" 2>/dev/null
    fail "the C twins do not build and run"
  fi

  echo "== 7b. data against cc, through both links: i128 initializers and thread-local alignment"
  if cc -O2 "$XFIX/wide_init_twin.c" -o "$WORK/wide_init_twin.bin" >"$WORK/wide_init_twin.log" 2>&1 \
      && run_program "$WORK/wide_init_twin.bin" "$WORK/wide_init_twin" && [ "$(cat "$WORK/wide_init_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/tls_align_twin.c" "$FIX/rt_stub.c" -lpthread -o "$WORK/tls_align_twin.bin" >"$WORK/tls_align_twin.log" 2>&1 \
      && run_program "$WORK/tls_align_twin.bin" "$WORK/tls_align_twin" && [ "$(cat "$WORK/tls_align_twin.status")" = 0 ] \
      && cc -O2 "$XFIX/tls_data_twin.c" "$FIX/rt_stub.c" -lpthread -o "$WORK/tls_data_twin.bin" >"$WORK/tls_data_twin.log" 2>&1 \
      && run_program "$WORK/tls_data_twin.bin" "$WORK/tls_data_twin" && [ "$(cat "$WORK/tls_data_twin.status")" = 0 ]; then
    for allocator in linear pin; do
      for check in check_wide_init check_tls_align; do
        if IYI_NATIVE_REGALLOC=$allocator "$check" "$DRV" >"$WORK/$check.$allocator.log" 2>&1; then
          echo "$check under $allocator: equal to the C twin through cc and through the ELF executable linker"
        else
          cat "$WORK/$check.$allocator.log"
          fail "$check under $allocator"
        fi
      done
    done
  else
    cat "$WORK/wide_init_twin.log" "$WORK/tls_align_twin.log" "$WORK/tls_data_twin.log" 2>/dev/null
    fail "the data twins do not build and run"
  fi

  echo "== 7c. a section aligned past its group's start lies on its boundary: the objects state it and the linker places it"
  for allocator in linear pin; do
    if IYI_NATIVE_REGALLOC=$allocator check_link_align "$DRV" >"$WORK/check_link_align.$allocator.log" 2>&1; then
      echo "check_link_align under $allocator: $(grep -c ' at 0x' "$WORK/check_link_align.$allocator.log") addresses on a 64-byte boundary, and the program exits 0"
    else
      cat "$WORK/check_link_align.$allocator.log"
      fail "check_link_align under $allocator"
    fi
  done

  echo "== 7d. the hosted front end's thread-local forms: the @TPOFF asm read and the loads through %fs"
  if cc -O2 "$XFIX/tls_hosted_twin.c" -o "$WORK/tls_hosted_twin.bin" >"$WORK/tls_hosted_twin.log" 2>&1 \
      && run_program "$WORK/tls_hosted_twin.bin" "$WORK/tls_hosted_twin" && [ "$(cat "$WORK/tls_hosted_twin.status")" = 0 ]; then
    for allocator in linear pin; do
      if IYI_NATIVE_REGALLOC=$allocator check_tls_hosted "$DRV" >"$WORK/check_tls_hosted.$allocator.log" 2>&1; then
        echo "check_tls_hosted under $allocator: $(wc -l <"$WORK/tls_hosted_twin.out" | tr -d ' ') lines equal to the C twin through cc and through the ELF executable linker, and no unused undefined symbol"
      else
        cat "$WORK/check_tls_hosted.$allocator.log"
        fail "check_tls_hosted under $allocator"
      fi
    done
  else
    cat "$WORK/tls_hosted_twin.log" 2>/dev/null
    fail "the tls_hosted twin does not build and run"
  fi

  echo "== 7e. the C subset: its functions run as glibc's, a program's own definition wins, and any other C name is refused"
  for allocator in linear pin; do
    if IYI_NATIVE_REGALLOC=$allocator check_libc_subset "$DRV" >"$WORK/check_libc_subset.$allocator.log" 2>&1; then
      echo "check_libc_subset under $allocator: $(grep -c ' status ' "$WORK/check_libc_subset.$allocator.log") programs equal to cc and glibc, getppid refused, and a defined malloc with the subset's realloc refused"
    else
      cat "$WORK/check_libc_subset.$allocator.log"
      fail "check_libc_subset under $allocator"
    fi
  done

  echo "== 7f. a constant nothing reaches is not in the object, and one reached through another is"
  if check_dead_constants "$DRV" >"$WORK/check_dead_constants.log" 2>&1; then
    sed -e 's/^/  /' "$WORK/check_dead_constants.log"
  else
    cat "$WORK/check_dead_constants.log"
    fail "check_dead_constants"
  fi

  echo "== 8. no instruction addresses memory below rsp: the red zone is never used"
  disassembler=${LLVM_OBJDUMP:-}
  [ -n "$disassembler" ] && command -v "$disassembler" >/dev/null 2>&1 || disassembler=$(command -v llvm-objdump || command -v objdump || true)
  if [ -z "$disassembler" ]; then
    fail "no objdump to disassemble the objects with"
  else
    scanned=0
    for obj in "$WORK"/x/*.o "$WORK"/t.*.o "$START" "$WORK/elf_hello.o"; do
      [ -f "$obj" ] || continue
      "$disassembler" -d "$obj" >"$WORK/disasm.txt" 2>"$WORK/disasm.err" || { fail "$(basename "$obj") does not disassemble"; continue; }
      scanned=$((scanned + $(grep -c '^[0-9a-f]* <' "$WORK/disasm.txt")))
      if grep -E -- '-0x[0-9a-f]+\(%rsp\)|-[0-9]+\(%rsp\)' "$WORK/disasm.txt" | head -n 3 | grep -q .; then
        grep -E -- '-0x[0-9a-f]+\(%rsp\)|-[0-9]+\(%rsp\)' "$WORK/disasm.txt" | head -n 3
        fail "$(basename "$obj") addresses memory below rsp"
      fi
    done
    [ "$scanned" -gt 100 ] || fail "the red zone scan read only $scanned functions"
    echo "scanned $scanned functions: none addresses memory below rsp"
  fi

  echo "== 8b. atomics: every cmpxchg and xadd is locked, a seq_cst store is an xchg and a seq_cst fence an mfence"
  for allocator in linear pin; do
    if IYI_NATIVE_REGALLOC=$allocator check_atomic_shape "$DRV" >"$WORK/atomic_shape.$allocator.log" 2>&1; then
      echo "under $allocator: $(tr '\n' ';' <"$WORK/atomic_shape.$allocator.log")"
    else
      cat "$WORK/atomic_shape.$allocator.log"
      fail "the atomics fixture's instructions under $allocator"
    fi
  done

  echo "== 8c. inline asm: the statements a processor without FMA does not run are read from the object"
  if "$disassembler" -d "$WORK/t.asm_rt.o" >"$WORK/asm_rt.txt" 2>/dev/null \
      && grep -q 'vfmadd213sd' "$WORK/asm_rt.txt" && grep -q 'roundsd' "$WORK/asm_rt.txt" \
      && grep -q 'xgetbv' "$WORK/asm_rt.txt" && grep -q 'cpuid' "$WORK/asm_rt.txt"; then
    echo "asm_rt's object holds vfmadd213sd, roundsd, xgetbv and cpuid"
  else
    fail "asm_rt's object does not disassemble to the statements its templates hold"
  fi

  echo "== 8d. an instruction that writes the low part of an xmm register finds the register cleared"
  check_partial_write "$DRV" || fail "a partial write waits for what its register held"
  check_trap_after_call "$DRV" || fail "a ud2 follows a call where code of the function does, or a function or an unreachable block lost its own"

  check_float_places "$DRV" || fail "a float is taken from the wrong place"
  check_quiet_asm "$DRV" || fail "what lives over an asm statement is in the wrong place"

  echo "== 9. differential run: generated programs print what the Python reference computed"
  SEEDS="1 2 3 5 8 13 21 34 55 89 144 233 377 610 987 1597 2584 4181 6765 10946 17711 28657 46368 75025"
  generated=0
  for seed in $SEEDS; do
    if ! "$PY" "$(native_path "$REPO/bench/native_amd64_gen.py")" "$seed" "$(native_path "$WORK/g$seed.ir")" "$(native_path "$WORK/g$seed.expected")"; then
      fail "seed $seed: the generator failed"
      continue
    fi
    for allocator in linear pin; do
      if IYI_NATIVE_REGALLOC=$allocator "$DRV" obj "$(native_path "$WORK/g$seed.ir")" "$(native_path "$WORK/g$seed.o")" >"$WORK/g$seed.log" 2>&1 \
          && cc "$WORK/g$seed.o" "$FIX/rt_stub.c" -o "$WORK/g$seed.bin" >"$WORK/g$seed.link.log" 2>&1 \
          && run_program "$WORK/g$seed.bin" "$WORK/g$seed" \
          && { cat "$WORK/g$seed.out"; echo "status $(cat "$WORK/g$seed.status")"; } >"$WORK/g$seed.got" \
          && cmp -s "$WORK/g$seed.got" "$WORK/g$seed.expected"; then
        generated=$((generated + 1))
      else
        cat "$WORK/g$seed.log" 2>/dev/null
        diff "$WORK/g$seed.got" "$WORK/g$seed.expected" 2>/dev/null | head -n 6
        fail "seed $seed under $allocator: the program does not print what the reference computed"
      fi
    done
  done
  echo "$generated generated runs equal to the reference (24 seeds, two allocators)"
  [ "$generated" -eq 48 ] || fail "not every generated program ran equal"
else
  host_limited "the libc-free program, the System V fixtures, the red zone scan and the differential run need Linux x86_64"
fi

# A detector returns 0 for a match, 1 for a real mismatch and 124 for an invalid setup. prove_mutation's sixth
# argument is the tool the mutated file is part of: native_cg, whose mutant the detector is given as its driver,
# or link_elf, whose mutant stands in as $LINKER while the detector runs with the pristine driver.
mutation_total=0
mutation_caught=0
mutation_limited=0
prove_mutation() {
  local name=$1 file="$REPO/$2" old=$3 new=$4 check=$5 tool=${6:-native_cg}
  local backup mut patch_status check_status pristine_linker=$LINKER
  mutation_total=$((mutation_total + 1))
  if [ "$runs" -ne 1 ]; then
    host_limited "mutation $name: its detector runs an x86_64 Linux program"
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
  elif ! build_tool "$mut" "$tool"; then
    tail -n 20 "$WORK/build.$(basename "$mut").log"
    fail "mutation $name: INVALID mutant $tool build"
  else
    if [ "$tool" = link_elf ]; then
      LINKER=$mut
      "$check" "$DRV" >"$WORK/mutation-check.log" 2>&1
      check_status=$?
      LINKER=$pristine_linker
    else
      "$check" "$mut" >"$WORK/mutation-check.log" 2>&1
      check_status=$?
    fi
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

echo "== 10. mutations are each caught"
ISEL=src/compiler/native/amd64/isel.iyi
ENCODE=src/compiler/native/amd64/encode_fn.iyi
prove_mutation "two-address: the result is a fresh register, not the one the first source was copied into" "$ISEL" \
  '    m.defs << vop(d) # tied-destination' \
  '    m.defs << vop(gpr) # tied-destination' \
  check_arith
prove_mutation "two-address: the destination takes the second source, so a subtraction is b - b" "$ISEL" \
  '    move(vop(d), vop(a), false)
    m = xop(op)
    m.size = bits
    m.defs << vop(d) # tied-destination' \
  '    move(vop(d), vop(b), false)
    m = xop(op)
    m.size = bits
    m.defs << vop(d) # tied-destination' \
  check_hazards
prove_mutation "shift: the count is not moved into cl" "$ISEL" \
  '    move(phys(rcx), vop(count), false) # shift-count-in-cl' \
  '    move(phys(rcx), vop(count), false) if false # shift-count-in-cl' \
  check_hazards
prove_mutation "division: rdx is not zeroed before an unsigned divide" "$ISEL" \
  '      z.imm = 0_i64
      emit(z)' \
  '      z.imm = 0_i64' \
  check_hazards
prove_mutation "division: the remainder is read from rax" "$ISEL" \
  '    move(vop(r), phys(rdx), false) # remainder-from-rdx' \
  '    move(vop(r), phys(rax), false) # remainder-from-rdx' \
  check_arith
prove_mutation "flags: a zero is written as xor between a compare and the setcc that reads it" "$ENCODE" \
  '    if value >= 0_i64 && value <= 4294967295_i64
      put(mov_reg_imm(32, rd, value))' \
  '    if value == 0_i64
      put(alu(6, 32, rd, rd))
    elsif value >= 0_i64 && value <= 4294967295_i64
      put(mov_reg_imm(32, rd, value))' \
  check_hazards
prove_mutation "flags: a zero is made an xor though the setcc behind it reads the compare" src/compiler/native/amd64/peephole.iyi \
  '    if reads_flags?(op, inst) || !inst.asm.nil? || op == XOp::JmpInd # flags-read-here' \
  '    if !inst.asm.nil? || op == XOp::JmpInd # flags-read-here' \
  check_hazards
prove_mutation "rip-relative: an address inside a global is the global's first byte" "$ISEL" \
  '    m.imm = off # near-addend' \
  '    m.imm = 0_i64 # near-addend' \
  check_hazards
prove_mutation "addresses: an element read and written is a lea of its own before both" "$ISEL" \
  'return unless (single || in_frame || only_accessed?(v)) && shape.terms.size == 1' \
  'return unless (single || in_frame) && shape.terms.size == 1' \
  check_shared
prove_mutation "addresses: a thread-local's element is named by each access, which makes its address again" "$ISEL" \
  'return if !single && thread_local_operand?(gep.args[0]) # element-thread-local' \
  '# element-thread-local' \
  check_tls_element
prove_mutation "addresses: a thread-local's element at a constant index is named by each access" "$ISEL" \
  'return if !single && thread_local_operand?(gep.args[0]) # element-thread-local' \
  'return if !single && !shape.terms.empty? && thread_local_operand?(gep.args[0]) # element-thread-local' \
  check_tls_element
prove_mutation "addresses: an index that is a sum of truth values goes into the displacement" "$ISEL" \
  'return if sum.type.bits == 1 # index-sum-bool' \
  '# index-sum-bool' \
  check_hazards
prove_mutation "widths: a zero extension from 32 bits is a 64-bit move, which keeps the upper half" "$ENCODE" \
  '        put(mov(32, reg(inst.uses[0]), reg(inst.defs[0]))) # zero-extend-32' \
  '        put(mov(64, reg(inst.uses[0]), reg(inst.defs[0]))) # zero-extend-32' \
  check_hazards
prove_mutation "widths: a zero extension from 8 or 16 bits is a 32-bit move, which keeps bits 8 to 31" "$ENCODE" \
  '        put(movzx(inst.imm.to_i32, 32, reg(inst.defs[0]), reg(inst.uses[0])))' \
  '        put(mov(32, reg(inst.uses[0]), reg(inst.defs[0])))' \
  check_hazards
prove_mutation "immediates: a 64-bit constant is written as a sign-extended 32-bit one" "$ENCODE" \
  '      put(movabs(rd, value)) # movabs-64' \
  '      put(mov_imm(64, rd, value)) # movabs-64' \
  check_hazards
prove_mutation "rip-relative: the displacement misses the 4-byte pc correction" "$ENCODE" \
  'mem_rip_sym(RelocKind::PcRel32, inst.sym, inst.imm))) # rip-relative-address' \
  'mem_rip_sym(RelocKind::PcRel32, inst.sym, inst.imm + 4_i64))) # rip-relative-address' \
  check_hazards
prove_mutation "variadic call: al says no xmm register carries an argument" "$ISEL" \
  '      count.imm = sse_used.to_i64 # variadic-al' \
  '      count.imm = 0_i64 # variadic-al' \
  check_abi
prove_mutation "frame: the stack size of a function with a record is rounded to 8 bytes, so a call is made on a misaligned stack" \
  src/compiler/native/frame.iyi \
  '  f.frame_size = round_up(offset, stack_align)' \
  '  f.frame_size = round_up(offset, 8_i64)' \
  check_abi
prove_mutation "frame: a function without a record leaves the return address out of its alignment" \
  src/compiler/native/frame.iyi \
  'round_up(bytes + 8_i64, stack_align) - 8_i64' \
  'round_up(bytes, stack_align)' \
  check_abi
prove_mutation "frame: a function that reads stack arguments through rbp does not set it" "$ISEL" \
  '    @mf.no_frame_record = false # record-for-stack-arguments' \
  '    nil # record-for-stack-arguments' \
  check_abi
prove_mutation "wide copy: the last move starts where the one before it ended, past the range" "$ISEL" \
  '      off = n - 16_i64 if off + 16_i64 > n # wide-copy-tail' \
  '      nil # wide-copy-tail' \
  check_wide_move
prove_mutation "wide fill: the last move starts where the one before it ended, past the range" "$ISEL" \
  '        off = n - 16_i64 if off + 16_i64 > n # wide-fill-tail' \
  '        nil # wide-fill-tail' \
  check_wide_move
prove_mutation "wide copy: ranges that may overlap are moved 16 bytes at a time" "$ISEL" \
  '    if !overlap && n >= 16_i64 &&' \
  '    if n >= 16_i64 &&' \
  check_wide_move
prove_mutation "frame: callee-saved registers are not saved in the prologue" \
  src/compiler/native/frame.iyi \
  '  m = new_inst(fn.isa, Role::SaveReg)' \
  '  m = MInst.new(0)' \
  check_abi
prove_mutation "parameters: a stack argument is read 8 bytes low, at the return address" "$ISEL" \
  '            m.imm = 16_i64 + loc.offset' \
  '            m.imm = 8_i64 + loc.offset' \
  check_abi
prove_mutation "System V: an eightbyte holding a float and an int is classed SSE" \
  src/compiler/native/amd64/abi.iyi \
  '    if classes[idx] == class_none || (classes[idx] == class_sse && wanted == class_integer)' \
  '    if classes[idx] == class_none' \
  check_abi
prove_mutation "call result: a narrow result is not canonicalised" "$ISEL" \
  '    settled = iyi && callee.is_a?(Function) && !callee.as(Function).declaration?' \
  '    settled = true' \
  check_narrow_call
prove_mutation "internal result in memory: every leaf is written at the buffer's first word" "$ISEL" \
  '        store_leaf(vals[k], vop(@iyi_result_vreg), flat[k][0], flat[k][1])' \
  '        store_leaf(vals[k], vop(@iyi_result_vreg), 0_i64, flat[k][1])' \
  check_iyiresult
prove_mutation "targets: any x86_64 triple takes the System V description, so a Windows module is compiled for Linux" \
  src/compiler/native/targets.iyi \
  '  if arch == "x86_64" && mod.target.linux? # x86_64-linux-only' \
  '  if arch == "x86_64" # x86_64-linux-only' \
  check_no_target
ABI=src/compiler/native/amd64/abi.iyi
prove_mutation "i128 add: the high halves add without the carry" "$ISEL" \
  'tied(XOp::Adc, a[1], b[1])) # wide-add-carry' \
  'tied(XOp::Add, a[1], b[1])) # wide-add-carry' \
  check_wide
prove_mutation "i128 shift: an amount of 64 or more is taken as the amount less 64, with no half moved" "$ISEL" \
  '      return [cmov_cc(zero, lo, cc_ne), cmov_cc(lo, hi, cc_ne)] # wide-shift-over-63' \
  '      return [lo, hi] # wide-shift-over-63' \
  check_wide
prove_mutation "i128 compare: the high halves subtract without the borrow of the low ones" "$ISEL" \
  '    tied(XOp::Sbb, x[1], y[1]) # wide-compare-borrow' \
  '    tied(XOp::Sub, x[1], y[1]) # wide-compare-borrow' \
  check_wide_abi
prove_mutation "i128 multiply: the high half of a 64 x 64 product is read from rax" "$ISEL" \
  '    move(vop(hi), phys(rdx), false) # wide-mul-high-half' \
  '    move(vop(hi), phys(rax), false) # wide-mul-high-half' \
  check_wide
prove_mutation "System V: an i128 on the stack is not aligned to 16 bytes" "$ABI" \
  '        stack = ((stack + 15_i64) // 16_i64) * 16_i64 # i128-stack-alignment' \
  '        stack = stack + 0_i64 # i128-stack-alignment' \
  check_wide_abi
prove_mutation "System V: an i128 that goes to the stack takes the last free register with it" "$ABI" \
  '        stack = ((stack + 15_i64) // 16_i64) * 16_i64 # i128-stack-alignment' \
  '        stack = ((stack + 15_i64) // 16_i64) * 16_i64 # i128-stack-alignment
        gpr_next = desc.integer_args.size' \
  check_wide_abi
prove_mutation "atomics: cmpxchg is written without the lock prefix" "$ENCODE" \
  'put(with_mem(locked(cmpxchg(inst.size, reg(inst.uses[1]), 0)), mem_base(reg(inst.uses[0]), 0_i64))) # lock-cmpxchg' \
  'put(with_mem(cmpxchg(inst.size, reg(inst.uses[1]), 0), mem_base(reg(inst.uses[0]), 0_i64))) # lock-cmpxchg' \
  check_atomic_shape
prove_mutation "atomics: xadd is written without the lock prefix" "$ENCODE" \
  'put(with_mem(locked(xadd(inst.size, reg(inst.defs[0]), 0)), mem_base(reg(inst.uses[1]), 0_i64))) # lock-xadd' \
  'put(with_mem(xadd(inst.size, reg(inst.defs[0]), 0), mem_base(reg(inst.uses[1]), 0_i64))) # lock-xadd' \
  check_atomic_shape
prove_mutation "atomics: a seq_cst store is a plain mov" "$ISEL" \
  '    exchange(ptr, v, bits) # seq-cst-store-xchg' \
  '    store_leaf(v, vop(ptr), 0_i64, t) # seq-cst-store-xchg' \
  check_atomic_shape
prove_mutation "atomics: a seq_cst fence emits nothing" "$ISEL" \
  '    emit(xop(XOp::Mfence)) if aux.ordering == Ordering::SeqCst' \
  '    emit(xop(XOp::Mfence)) if false' \
  check_atomic_shape
prove_mutation "atomics: the expected value of a cmpxchg is not moved into rax" "$ISEL" \
  '    move(phys(rax), vop(expected), false) # cmpxchg-expected-in-rax' \
  '    move(phys(rax), vop(expected), false) if false # cmpxchg-expected-in-rax' \
  check_atomics
prove_mutation "atomics: the success flag of a cmpxchg reads the opposite of ZF" "$ISEL" \
  '    won = set_flag(cc_e) # cmpxchg-success-from-zf' \
  '    won = set_flag(cc_ne) # cmpxchg-success-from-zf' \
  check_atomics
prove_mutation "atomics: atomicrmw sub adds its operand" "$ISEL" \
  '      d = rmw == "sub" ? tied_imm(XOp::Neg, value, 0_i64) : copy_reg(value) # rmw-sub-negates' \
  '      d = copy_reg(value) # rmw-sub-negates' \
  check_atomic
prove_mutation "thread-locals: the thread pointer is read from %gs" "$ENCODE" \
  'mem_abs(1, 0_i64))) # thread-pointer-from-fs' \
  'mem_abs(2, 0_i64))) # thread-pointer-from-fs' \
  check_tls_two
prove_mutation "thread-locals: the address is the thread pointer, without the variable's offset" "$ENCODE" \
  'mem_base_sym(reg(inst.uses[0]), RelocKind::X86TpOff32, inst.sym, 0_i64))) # tpoff-relocation' \
  'mem_base(reg(inst.uses[0]), 0_i64))) # tpoff-relocation' \
  check_tls_two
prove_mutation "thread-locals: the offset from the thread pointer is 8 bytes high" "$ENCODE" \
  'mem_base_sym(reg(inst.uses[0]), RelocKind::X86TpOff32, inst.sym, 0_i64))) # tpoff-relocation' \
  'mem_base_sym(reg(inst.uses[0]), RelocKind::X86TpOff32, inst.sym, 8_i64))) # tpoff-relocation' \
  check_tls_abi
prove_mutation "thread-locals: a thread-local named by the access itself is read rip-relative" "$ISEL" \
  '    return nil if g.tls != TlsModel::None
    external' \
  '    external' \
  check_tls_hosted
prove_mutation "rip-relative: a leaf of a global is loaded at the global's own address" "$ENCODE" \
  'inst.sym, inst.imm)) # rip-relative-load' \
  'inst.sym, 0_i64)) # rip-relative-load' \
  check_hazards
prove_mutation "rip-relative: a leaf of a global is stored at the global's own address" "$ENCODE" \
  'inst.sym, inst.imm)) # rip-relative-store' \
  'inst.sym, 0_i64)) # rip-relative-store' \
  check_hazards
prove_mutation "frame: an element at a register's index is read as far into the frame whatever slot its array has" "$ENCODE" \
  'reg(index), scale, slot.disp + disp) # frame-index-base' \
  'reg(index), scale, disp) # frame-index-base' \
  check_hazards
prove_mutation "frame: an element of a frame array is taken one byte an index" "$ISEL" \
  'shape.terms[0][1].to_i32, 0_i64) # frame-index' \
  '1, 0_i64) # frame-index' \
  check_hazards
prove_mutation "thread-locals: a load folded into %fs is made through %gs" "$ENCODE" \
  'mem_abs_sym(1, RelocKind::X86TpOff32, inst.sym, inst.imm)) # tpoff-load' \
  'mem_abs_sym(2, RelocKind::X86TpOff32, inst.sym, inst.imm)) # tpoff-load' \
  check_tls_hosted
prove_mutation "thread-locals: a store folded into %fs lands one word past the variable" "$ENCODE" \
  'mem_abs_sym(1, RelocKind::X86TpOff32, inst.sym, inst.imm)) # tpoff-store' \
  'mem_abs_sym(1, RelocKind::X86TpOff32, inst.sym, inst.imm + 8_i64)) # tpoff-store' \
  check_tls_hosted
prove_mutation "thread-locals: an offset another instruction reads too is folded away with the address" "$ISEL" \
  '    return nil unless single_local_use?(first, block) && single_local_use?(second, block)' \
  '    return nil unless single_local_use?(first, block)' \
  check_tls_hosted
prove_mutation "thread-locals: an address kept across a call that moves the fiber is made again after the call" "$ISEL" \
  '        return false # tls-fold-past-call' \
  '        left = left + 0 # tls-fold-past-call' \
  check_tls_hosted
prove_mutation "sign extension: an i1 is left as the 0 or 1 its register holds" "$ISEL" \
  'bind_result(i, [signed_value(src, src_type)]) # sext-canonical' \
  'bind_result(i, [src]) # sext-canonical' \
  check_hazards
prove_mutation "frame operands: a 32-bit checked operation reads its slot in 64 bits, so its overflow is not seen" src/compiler/native/amd64/peephole.iyi \
  '        m.size = second.size
        m.cond = register_alu_digit(sop)' \
  '        m.size = 64
        m.cond = register_alu_digit(sop)' \
  check_hazards
prove_mutation "partial writes: no register is cleared ahead" "$ENCODE" \
  '    put(sse(0, 0x57, false, d, d)) unless d == source # partial-write-cleared' \
  '    return if d == source # partial-write-cleared' \
  check_partial_write
prove_mutation "partial writes: an asm statement is left to wait" "$ENCODE" \
  '      clear_ahead(reg(inst.defs[0]), -1) # asm-partial-write' \
  '      # asm-partial-write' \
  check_partial_write
prove_mutation "partial writes: a statement's register is cleared though it reads it" "$ENCODE" \
  ' && !inst.uses.any? { |u| u.reg == inst.defs[0].reg }' \
  '' \
  check_partial_write
prove_mutation "traps: every failure call keeps its ud2" "$ENCODE" \
  'if called && eh.nil? && inst.opcode == ud2_code && inst.imm == 1_i64 # trap-after-call' \
  'if false # trap-after-call' \
  check_trap_after_call
prove_mutation "traps: llvm.trap behind a call is left out" "$ENCODE" \
  'inst.opcode == ud2_code && inst.imm == 1_i64 # trap-after-call' \
  'inst.opcode == ud2_code # trap-after-call' \
  check_trap_after_call
prove_mutation "traps: an unreachable block loses its ud2 to the call before it" "$ENCODE" \
  'called = false # whether this block' \
  'called = after_call # whether this block' \
  check_trap_after_call
prove_mutation "traps: a function that ends in a failure call loses its ud2" "$ENCODE" \
  '  enc.emit(trap) if trap && trap_at == enc.here # trap-ends-function' \
  '' \
  check_trap_after_call
prove_mutation "float: zero is made in a general register" "$ISEL" \
  ' unless bits == 0_i64 # float-zero' \
  ' # float-zero' \
  check_float_places
prove_mutation "global: what lies outside one is read by its name" "$ISEL" \
  '    return nil unless offset >= 0_i64 && offset < @layout.alloc_size(gep.args[0].as(Global).value_type) # direct-inside' \
  '    # direct-inside' \
  check_float_places
prove_mutation "asm: every statement is taken for a call" "$ISEL" \
  '    statement.quiet = !aux.side_effects' \
  '    statement.quiet = false && !aux.side_effects' \
  check_quiet_asm
prove_mutation "asm: a statement that touches memory is taken for none" "$ISEL" \
  ' && !clobbers.any? { |item| item.includes?("memory") }' \
  '' \
  check_quiet_asm
prove_mutation "switch search: the lower half is taken on greater, not on less" "$ISEL" \
  '    branch_if(cc_l, below.index)' \
  '    branch_if(cc_g, below.index)' \
  check_hazards
prove_mutation "switch search: the lower half leaves out its highest key" "$ISEL" \
  '    switch_tree_node(v, keys, order, dests, fallback, lo, mid - 1)' \
  '    switch_tree_node(v, keys, order, dests, fallback, lo, mid - 2)' \
  check_hazards
prove_mutation "jump table: a value outside the table is not sent to the default" "$ISEL" \
  '    branch_if(cc_a, default_dest) # table-range-check' \
  '    branch_if(cc_a, default_dest) if false # table-range-check' \
  check_jump_dense
prove_mutation "jump table: the range check is signed, so a value below the lowest case indexes the table" "$ISEL" \
  '    branch_if(cc_a, default_dest) # table-range-check' \
  '    branch_if(cc_g, default_dest) # table-range-check' \
  check_jump_widths
prove_mutation "jump table: the index is the value, not the value less the lowest case" "$ISEL" \
  '    index = alu_const(XOp::Sub, XOp::SubImm, v, plan.low) # table-index-from-low' \
  '    index = v # table-index-from-low' \
  check_jump_widths
prove_mutation "jump table: the entries are read eight bytes apart" "$ISEL" \
  '    load.size = 32 # table-entry-scale' \
  '    load.size = 64 # table-entry-scale' \
  check_jump_dense
prove_mutation "jump table: an entry is read without its sign, so a block below the table is missed" "$ISEL" \
  '    load.signed = true # table-entry-signed' \
  '    load.signed = false # table-entry-signed' \
  check_jump_dense
prove_mutation "jump table: each entry is measured from itself, not from the table" src/compiler/native/jump_table.iyi \
  '        w.reloc(RelocKind::PcRel32, fn_symbol, block_offsets[t.targets[j]] + 4_i64 * j.to_i64) # table-entry-from-table' \
  '        w.reloc(RelocKind::PcRel32, fn_symbol, block_offsets[t.targets[j]]) # table-entry-from-table' \
  check_jump_dense
prove_mutation "jump table: the density rule is not read, so every switch is a compare chain" "$ISEL" \
  '    unless plan.nil?
      lower_jump_table(i, plan.as(SwitchTable), keys)' \
  '    unless plan.nil? || true
      lower_jump_table(i, plan.as(SwitchTable), keys)' \
  check_switch_forms
prove_mutation "inline asm: every input reference is written as the first input's register" src/compiler/native/mir.iyi \
  '        acc << (yield inst.uses[used].reg, @bits[k])' \
  '        acc << (yield inst.uses[0].reg, @bits[k])' \
  check_asm_rt
prove_mutation "inline asm: an input is not moved into the register its constraint names" "$ISEL" \
  '      move(pre_dst[k], vop(pre_src[k]), @mf.vreg_classes[pre_src[k]] == RegClass::Fpr) # asm-input-into-register' \
  '      move(pre_dst[k], vop(pre_src[k]), @mf.vreg_classes[pre_src[k]] == RegClass::Fpr) if false # asm-input-into-register' \
  check_x86_asm_explicit
prove_mutation "inline asm: a narrow output is not normalised" "$ISEL" \
  '      regs << (t.float? ? v : canon(v, t)) # canon-asm-output' \
  '      regs << v # canon-asm-output' \
  check_x86_narrow_asm
prove_mutation "frame: a callee-saved register a template writes is not saved" src/compiler/native/frame.iyi \
  '  saves = regs_of(fn).callee_gprs.to_a + regs_of(fn).callee_fprs.to_a' \
  '  saves = regs_of(fn).callee_fprs.to_a' \
  check_x86_asm_clobber
prove_mutation "frame: a callee-saved register an asm input is staged into is not saved" src/compiler/native/frame.iyi \
  '  saves = regs_of(fn).callee_gprs.to_a + regs_of(fn).callee_fprs.to_a' \
  '  saves = regs_of(fn).callee_fprs.to_a' \
  check_asm_rt
prove_mutation "pin: a parameter is pinned to a register an asm input is staged into" src/compiler/native/regalloc.iyi \
  '    pool << r unless named[r] # pin-skips-named-register' \
  '    pool << r # pin-skips-named-register' \
  check_asm_rt_pin
prove_mutation "linear: a value live out of its block is not counted as crossing the block's call" src/compiler/native/regalloc_linear.iyi \
  '      copy_words(live, @live_out[b])
      insts = @fn.blocks[b].insts
      unwind = unwind_live(b)' \
  '      live = bit_row(@vcount)
      insts = @fn.blocks[b].insts
      unwind = unwind_live(b)' \
  check_hazards
prove_mutation "rounding: the result does not take the argument's sign, so -0.5 truncates to +0" "$ISEL" \
  '    signed_bits = tied(XOp::Or, move_bits_to_gp(r, bits), tied(XOp::And, xbits, const_gpr(sign))) # round-keeps-sign' \
  '    signed_bits = move_bits_to_gp(r, bits) # round-keeps-sign' \
  check_fpint
prove_mutation "rounding: ceil steps away from zero for a negative argument, as floor does" "$ISEL" \
  '          away = mode == 2 ? tied_imm(XOp::XorImm, negative, 1_i64) : negative # floor-ceil-direction' \
  '          away = negative # floor-ceil-direction' \
  check_fpint
prove_mutation "rounding: round does not step at exactly a half" "$ISEL" \
  '          step = set_flag(cc_ae) # round-half-away' \
  '          step = set_flag(cc_a) # round-half-away' \
  check_fpint
prove_mutation "rounding: a value of 2^52 or more goes through the integer conversion too" "$ISEL" \
  '    bind_result(i, [move_bits_to_fp(cmov_cc(signed_bits, xbits, cc_l), bits)]) # round-only-below-whole' \
  '    bind_result(i, [move_bits_to_fp(signed_bits, bits)]) # round-only-below-whole' \
  check_fpint
prove_mutation "rounding: roundeven adds 2^52 and does not take it back" "$ISEL" \
  '      r = ftied(XOp::FSub, ftied(XOp::FAdd, a, c, bits), c, bits)' \
  '      r = ftied(XOp::FAdd, a, c, bits)' \
  check_fpint
prove_mutation "maxnum: the smaller operand is taken" "$ISEL" \
  '      ucomi(a, b, bits) # max-takes-the-larger' \
  '      ucomi(b, a, bits) # max-takes-the-larger' \
  check_fpint
prove_mutation "minnum and maxnum: a NaN second operand is the result" "$ISEL" \
  '    bind_result(i, [move_bits_to_fp(cmov_cc(abits, picked, cc_p), bits)]) # minmax-nan-second' \
  '    bind_result(i, [move_bits_to_fp(picked, bits)]) # minmax-nan-second' \
  check_fpint
prove_mutation "saturating conversion: a value above the signed range is the smallest integer" "$ISEL" \
  '    v = cmov_cc(largest, raw, cc_ae) # sat-signed-upper-bound' \
  '    v = raw # sat-signed-upper-bound' \
  check_fpint
prove_mutation "saturating conversion: a NaN is not zero" "$ISEL" \
  '    v = cmov_cc(zero, v, cc_p) # sat-nan-is-zero' \
  '    v = copy_reg(v) # sat-nan-is-zero' \
  check_fpint
prove_mutation "saturating conversion: a negative value is not zero in an unsigned 64-bit result" "$ISEL" \
  '      bind_result(i, [cmov_cc(v, zero, cc_a)]) # sat-unsigned-negative-is-zero' \
  '      bind_result(i, [v]) # sat-unsigned-negative-is-zero' \
  check_fpint
prove_mutation "saturating conversion: a narrow result is not held to its upper bound" "$ISEL" \
  '      v = cmov_cc(top, v, cc_g) # sat-narrow-upper-bound' \
  '      v = copy_reg(v) # sat-narrow-upper-bound' \
  check_fpint
prove_mutation "i128 initializer: the high word is the sign of the low one, not the constant's" \
  src/compiler/native/emit.iyi \
  '      i.int_words(t.bits).each do |word| # wide-initializer-words' \
  '      [i.aux_int, (i.aux_int < 0_i64 ? -1_i64 : 0_i64)].each do |word| # wide-initializer-words' \
  check_wide_init
prove_mutation "thread-locals: .tdata states a word's alignment whatever its globals ask for" \
  src/compiler/native/thread_locals.iyi \
  '      tdata_align = align if align > tdata_align # tdata-section-alignment' \
  '      tdata_align = align if false # tdata-section-alignment' \
  check_tls_align
prove_mutation "thread-locals: .tbss states a word's alignment whatever its globals ask for" \
  src/compiler/native/thread_locals.iyi \
  '      tbss_align = align if align > tbss_align # tbss-section-alignment' \
  '      tbss_align = align if false # tbss-section-alignment' \
  check_tls_align
prove_mutation "i128 extension: a zero extension of a narrow value keeps its sign in the low word" "$ISEL" \
  '      words = [op == Op::ZExt ? zext(src, src_type) : signed_value(src, src_type)] of Int32' \
  '      words = [signed_value(src, src_type)] of Int32' \
  check_wide_ops
prove_mutation "i128 truncation: a narrow result is the low word as it is, not normalised" "$ISEL" \
  '    if op == Op::Trunc
      bind_result(i, [(i.aux_int & 2_i64) != 0_i64 || not_negative?(i) || low_half_only?(i) ? src : canon(src, t)]) # trunc-in-range' \
  '    if op == Op::Trunc
      bind_result(i, [i128?(src_type) || not_negative?(i) || low_half_only?(i) ? src : canon(src, t)]) # trunc-in-range' \
  check_wide_ops
prove_mutation "i128 division: udiv calls the signed helper" "$ISEL" \
  '      name = "__iyi_native_udivti3"' \
  '      name = "__iyi_native_divti3"' \
  check_wide_ops
prove_mutation "i128 division: urem calls the signed helper" "$ISEL" \
  '      name = "__iyi_native_umodti3"' \
  '      name = "__iyi_native_modti3"' \
  check_wide_ops
prove_mutation "i128 conversion: fptosi calls the unsigned helper and fptoui the signed one" "$ISEL" \
  'call_wide_helper(signed ? "__iyi_native_fptosi_sat_i128" : "__iyi_native_fptoui_sat_i128", [] of Int32, value)' \
  'call_wide_helper(signed ? "__iyi_native_fptoui_sat_i128" : "__iyi_native_fptosi_sat_i128", [] of Int32, value)' \
  check_wide_ops
prove_mutation "i128 conversion: a float goes to the helper as it is, not as a double" "$ISEL" \
  '    value = src_bits == 32 ? convert(XOp::CvtF2F, src, 64, true) : src' \
  '    value = src' \
  check_wide_ops
prove_mutation "i128 signed multiply: an overflow of the magnitudes' cross terms is not one" "$ISEL" \
  '    [lo, hi, tied(XOp::Or, mag[2], bad)]' \
  '    [lo, hi, bad]' \
  check_wide_ops
prove_mutation "atomics: an 8-bit min or max compares the value a lost exchange found without extending it" "$ISEL" \
  '      lhs = signed ? canon(old, t) : zext(old, t)' \
  '      lhs = signed ? (bits == 8 ? old : canon(old, t)) : zext(old, t)' \
  check_atomic
prove_mutation "atomics: a 16-bit min or max compares the value a lost exchange found without extending it" "$ISEL" \
  '      lhs = signed ? canon(old, t) : zext(old, t)' \
  '      lhs = signed ? (bits == 16 ? old : canon(old, t)) : zext(old, t)' \
  check_atomic
prove_mutation "atomics: the success flag of a cmpxchg is read after the value found is normalised" "$ISEL" \
  '    won = set_flag(cc_e) # cmpxchg-success-from-zf
    bind_result(i, [canon(found, t), won])' \
  '    value = canon(found, t)
    won = set_flag(cc_e) # cmpxchg-success-from-zf
    bind_result(i, [value, won])' \
  check_atomic
prove_mutation "inline asm: a fixed operand register is chosen without reading the clobbers" "$ISEL" \
  $'      taken << reg\n      taken << reg + 64 # a mark: the clobber is counted once' \
  '      taken << reg + 64 # a mark: the clobber is counted once' \
  check_asm_rt
LINK=src/compiler/native/link/elf_exe.iyi
prove_mutation "linker: .bss starts on a 16-byte boundary whatever its sections ask for" "$LINK" \
  'bss = exe_align(@rela_end, base_align(ExeConst::G_BSS, 16_i64)) # bss-group-base' \
  'bss = exe_align(@rela_end, 16_i64) # bss-group-base' \
  check_link_align link_elf
prove_mutation "linker: .data starts on a 16-byte boundary whatever its sections ask for" "$LINK" \
  'base_align(ExeConst::G_DATA, 16_i64)) # data-group-base' \
  '16_i64) # data-group-base' \
  check_link_align link_elf
prove_mutation "linker: an input .bss section is placed where the one before it ended, not at its alignment" "$LINK" \
  '          off = exe_align(@gsize[(gi).to_i32], sec.align.to_i64)' \
  '          off = g == ExeConst::G_BSS ? @gsize[(gi).to_i32] : exe_align(@gsize[(gi).to_i32], sec.align.to_i64)' \
  check_link_align link_elf
prove_mutation "linker: .tbss starts where .tdata ends, not at its alignment" "$LINK" \
  '    @tbss_base = exe_align(@gsize[ExeConst::G_TDATA.to_i32], @galign[ExeConst::G_TBSS.to_i32])' \
  '    @tbss_base = @gsize[ExeConst::G_TDATA.to_i32]' \
  check_tls_align link_elf
prove_mutation "linker: .text starts on a 16-byte boundary whatever its sections ask for" "$LINK" \
  '    text = exe_align(hdr, base_align(ExeConst::G_TEXT, 16_i64))' \
  '    text = exe_align(hdr, 16_i64)' \
  check_link_align link_elf
prove_mutation "linker: .eh_frame starts where .rodata ends, not on its 8-byte boundary" "$LINK" \
  '    ehframe = exe_align(ehhdr + @gsize[ExeConst::G_EHHDR.to_i32], base_align(ExeConst::G_EHFRAME, 8_i64))' \
  '    ehframe = exe_align(ehhdr + @gsize[ExeConst::G_EHHDR.to_i32], 1_i64)' \
  check_link_align link_elf
prove_mutation "linker: the thread block's size is not rounded to its alignment" "$LINK" \
  '    @tls_total = total > 0_i64 ? exe_align(total, @tls_align) : 0_i64' \
  '    @tls_total = total' \
  check_link_align link_elf
prove_mutation "sections: .data states a word's alignment whatever its globals ask for" src/compiler/native/driver.iyi \
  '      data_align = align if align > data_align # data-section-alignment' \
  '      data_align = align if false # data-section-alignment' \
  check_link_align
prove_mutation "sections: .rodata states a word's alignment whatever its globals ask for" src/compiler/native/driver.iyi \
  '      rodata_align = align if align > rodata_align # rodata-section-alignment' \
  '      rodata_align = align if false # rodata-section-alignment' \
  check_link_align
prove_mutation "sections: .bss states a word's alignment whatever its globals ask for" src/compiler/native/driver.iyi \
  '      bss_align = align if align > bss_align # bss-section-alignment' \
  '      bss_align = align if false # bss-section-alignment' \
  check_link_align
prove_mutation "sections: .text states the target's code alignment whatever its functions ask for" src/compiler/native/driver.iyi \
  '    text_align = align if align > text_align # text-section-alignment' \
  '    text_align = align if false # text-section-alignment' \
  check_link_align
prove_mutation "sections: a function that asks for an alignment starts on the target's own" src/compiler/native/driver.iyi \
  '    text.pad_to(align)                       # function-alignment' \
  '    text.pad_to(desc.code_align) # function-alignment' \
  check_link_align
prove_mutation "hosted thread-locals: a load through %fs reads at the pointer, without the thread pointer" "$ISEL" \
  '    vop(tied(XOp::Add, tp, first_leaf(pointer))) # fs-relative-load-base' \
  '    vop(first_leaf(pointer)) # fs-relative-load-base' \
  check_tls_hosted
prove_mutation "hosted thread-locals: a load at a variable's offset reads the word after it" "$ISEL" \
  '      bind_result(i, [load_leaf_tls(variable, 0_i64, i.type)]) # fs-poll-fold' \
  '      bind_result(i, [load_leaf_tls(variable, 8_i64, i.type)]) # fs-poll-fold' \
  check_tls_hosted
prove_mutation "hosted thread-locals: the @TPOFF read is based on the thread pointer, not on zero" "$ISEL" \
  '    m.uses << vop(const_gpr(0_i64))' \
  '    m.uses << vop(thread_pointer)' \
  check_tls_hosted
prove_mutation "objects: an undefined symbol that no relocation names stays in an x86_64 object" src/compiler/native/driver.iyi \
  '(every || (runtime_helper?(sym.name)' \
  '((every && false) || (runtime_helper?(sym.name)' \
  check_tls_hosted
prove_mutation "segments: a load through %gs is a load of the plain address" "$ISEL" \
  '      return nil unless plain_access?(pointer, "a load", ": 257, which is %fs, is the one that is") # segment-guard-load' \
  '      return nil unless true # segment-guard-load' \
  check_segment_refusals
prove_mutation "segments: a store through any segment is a store to the plain address" "$ISEL" \
  '    return unless plain_access?(i.args[1], "a store") # segment-guard-store' \
  '    return unless true # segment-guard-store' \
  check_segment_refusals
prove_mutation "segments: a cmpxchg through any segment exchanges at the plain address" "$ISEL" \
  '    return unless plain_access?(i.args[0], "cmpxchg") # segment-guard-cmpxchg' \
  '    return unless true # segment-guard-cmpxchg' \
  check_segment_refusals
prove_mutation "segments: an atomicrmw through any segment works at the plain address" "$ISEL" \
  '    return unless plain_access?(i.args[0], "atomicrmw") # segment-guard-atomicrmw' \
  '    return unless true # segment-guard-atomicrmw' \
  check_segment_refusals
prove_mutation "segments: a memset through any segment fills at the plain address" "$ISEL" \
  '    return unless plain_access?(i.args[0], "memset") # segment-guard-memset' \
  '    return unless true # segment-guard-memset' \
  check_segment_refusals
prove_mutation "segments: a memcpy asks about its destination only, and reads its source at the plain address" "$ISEL" \
  '    return unless plain_access?(i.args[0], what) && plain_access?(i.args[1], what) # segment-guard-transfer' \
  '    return unless plain_access?(i.args[0], what) # segment-guard-transfer' \
  check_segment_refusals
prove_mutation "segments: a byval argument is copied from the plain address" "$ISEL" \
  '      return if byval[0][k] > 0_i64 && !plain_access?(actual[k], "the copy of a byval argument") # segment-guard-byval' \
  '      return if false # segment-guard-byval' \
  check_segment_refusals
prove_mutation "alignment: a global asks for more than a page and is laid out" src/compiler/native/driver.iyi \
  '    if g.alignment.to_i64 > page # global-alignment-bound' \
  '    if false # global-alignment-bound' \
  check_page_bound
prove_mutation "alignment: a function asks for more than a page and is laid out" src/compiler/native/driver.iyi \
  '    if fn.alignment.to_i64 > page # function-alignment-bound' \
  '    if false # function-alignment-bound' \
  check_page_bound
prove_mutation "reader: an unnamed local of any number of digits is converted" src/compiler/ir/parser.iyi \
  '  return -1 if text.bytesize > 9
  i = 0' \
  '  i = 0' \
  check_named_refusals
prove_mutation "inline asm: a tie constraint of any number of digits is converted" src/compiler/native/asm/constraints.iyi \
  '    if body.bytesize > 9
      return ConstraintError.new("'"'"'#{text}'"'"': ties to output #{body}, and there are #{count} outputs")
    end
    tied = body.to_i' \
  '    tied = body.to_i' \
  check_named_refusals
LIBC_TEXT=src/compiler/native/rt/libc_linux_amd64_text.iyi
prove_mutation "C subset: every function of it is linked, so a program's own putchar clashes with the subset's" src/compiler/native/driver.iyi \
  '    if wanted.has_key?(fn.name) # libc-subset-member' \
  '    if true # libc-subset-member' \
  check_libc_subset link_elf
prove_mutation "C subset: no function of it is linked, so a program that calls exit is refused" src/compiler/native/driver.iyi \
  '  return nil if taken == 0 # libc-subset-none' \
  '  return nil if taken >= 0 # libc-subset-none' \
  check_libc_subset link_elf
prove_mutation "C subset: putchar gives back the int it was given, not the byte as unsigned char" "$LIBC_TEXT" \
  'lines << "  %u = and i32 %c, 255"' \
  'lines << "  %u = and i32 %c, 511"' \
  check_libc_subset link_elf
prove_mutation "C subset: malloc rounds a block to 8 bytes, so a block is not 16-byte aligned" "$LIBC_TEXT" \
  'lines << "  %rounded = and i64 %n15, -16"' \
  'lines << "  %rounded = and i64 %n15, -8"' \
  check_libc_subset link_elf
prove_mutation "C subset: puts gives the length without the newline" "$LIBC_TEXT" \
  'lines << "  %n1 = add i64 %len, 1"' \
  'lines << "  %n1 = add i64 %len, 0"' \
  check_libc_subset link_elf
prove_mutation "C subset: realloc of a block to 0 bytes gives a new block, not null as glibc's does" "$LIBC_TEXT" \
  'lines << "  %empty = icmp eq i64 %n, 0"' \
  'lines << "  %empty = icmp eq i64 %n, -1"' \
  check_libc_subset link_elf
prove_mutation "C subset: memcmp compares bytes as signed, so 200 comes below 's'" "$LIBC_TEXT" \
  'lines << "  %a32 = zext i8 %av to i32"' \
  'lines << "  %a32 = sext i8 %av to i32"' \
  check_libc_subset link_elf
prove_mutation "C subset: calloc never finds an overflow, so a product that wraps to 4 gives a 4-byte block" "$LIBC_TEXT" \
  'lines << "  %over = icmp ugt i64 %count, %max"' \
  'lines << "  %over = icmp ugt i64 %count, -1"' \
  check_libc_subset link_elf
prove_mutation "C subset: a program that defines malloc takes the subset's realloc, which reads a header its malloc never wrote" src/compiler/native/driver.iyi \
  '  unless own.empty? || needed.empty? # libc-subset-allocator' \
  '  unless true # libc-subset-allocator' \
  check_libc_subset link_elf
prove_mutation "C subset: realloc copies the old size into a smaller block, past its end" "$LIBC_TEXT" \
  'lines << "  %len = select i1 %less, i64 %had, i64 %n"' \
  'lines << "  %len = select i1 %less, i64 %had, i64 %had"' \
  check_libc_subset link_elf
prove_mutation "C subset: realloc(NULL, n) reads a header in front of null" "$LIBC_TEXT" \
  'lines << "  br i1 %none, label %fresh, label %sized"' \
  'lines << "  br i1 false, label %fresh, label %sized"' \
  check_libc_subset link_elf
prove_mutation "C subset: getpid issues getppid's system call (110)" "$LIBC_TEXT" \
  '@iyi_libc_syscall(i64 39, i64 0' \
  '@iyi_libc_syscall(i64 110, i64 0' \
  check_libc_subset link_elf
prove_mutation "C subset: time issues getpid's system call (39)" "$LIBC_TEXT" \
  '@iyi_libc_syscall(i64 201, i64 0' \
  '@iyi_libc_syscall(i64 39, i64 0' \
  check_libc_subset link_elf
prove_mutation "C subset: strchr looks for byte 1 whatever it is asked" "$LIBC_TEXT" \
  'lines << "  %want = trunc i32 %c to i8"' \
  'lines << "  %want = trunc i32 1 to i8"' \
  check_libc_subset link_elf
prove_mutation "C subset: memset gives null, not its destination" "$LIBC_TEXT" \
  'lines << "  ret ptr %dst"' \
  'lines << "  ret ptr null"' \
  check_libc_subset link_elf
prove_mutation "C subset: abs gives a negative argument back" "$LIBC_TEXT" \
  'lines << "  %r = select i1 %neg, i32 %m, i32 %x"' \
  'lines << "  %r = select i1 %neg, i32 %x, i32 %x"' \
  check_libc_subset link_elf
prove_mutation "C subset: labs gives a negative argument back" "$LIBC_TEXT" \
  'lines << "  %r = select i1 %neg, i64 %m, i64 %x"' \
  'lines << "  %r = select i1 %neg, i64 %x, i64 %x"' \
  check_libc_subset link_elf
# The selector's folds: each rewrite of a compare, an overflow flag, a division or an address is run against the
# hosted twin's results, so a wrong flag, a wrong shift or a wrong scale changes what the program prints.
prove_mutation "division: a signed quotient by a power of two is biased by the wrong count" "$ISEL" \
  '      bias = tied_imm(XOp::ShrImm, signs, (64 - shift).to_i64)' \
  '      bias = tied_imm(XOp::ShrImm, signs, (63 - shift).to_i64)' \
  check_fold_all
prove_mutation "division: a negative divisor keeps the sign of its magnitude's quotient" "$ISEL" \
  '      sign = tied_imm(XOp::XorImm, sign, -1_i64) if raw < 0_i64' \
  '      sign = tied_imm(XOp::XorImm, sign, -1_i64) if raw > 0_i64' \
  check_fold_all
prove_mutation "division: the reciprocal that needs one more bit is used without its correction" "$ISEL" \
  '    if magic.adjust' \
  '    if false' \
  check_fold_all
prove_mutation "division: the remainder adds the product it should take" "$ISEL" \
  '      quotient = tied(XOp::Sub, dividend, product)' \
  '      quotient = tied(XOp::Add, dividend, product)' \
  check_fold_all
prove_mutation "overflow: the branch reads the flags after an instruction that wrote them" "$ISEL" \
  '      unless (between.op == Op::ExtractValue && between.args[0] == op) || between == flag || (!hint.nil? && between == hint.as(Inst))
        return false
      end' \
  '      if false
        return false
      end' \
  check_overflow_order
prove_mutation "dead constants: every constant is written, reached or not" src/compiler/native/driver.iyi \
  '    todo << at if g.linkage == Linkage::External || !g.section.nil? || g.tls != TlsModel::None' \
  '    todo << at' \
  check_dead_constants
prove_mutation "dead constants: what a written constant names is not, so a string behind a table is lost" src/compiler/native/driver.iyi \
  '      todo << global_of[r.symbol] if r.symbol >= 0 && r.symbol < symbols && global_of[r.symbol] >= 0' \
  '      todo << at if r.symbol < 0' \
  check_dead_constants
printf 'mutations: %s total, %s caught, %s host-limited\n' "$mutation_total" "$mutation_caught" "$mutation_limited"
[ "$mutation_total" -eq 159 ] || fail "the mutation inventory is not 159"
if [ "$runs" -eq 1 ]; then
  [ "$mutation_caught" -eq 159 ] || fail "not every mutation was caught"
else
  [ "$mutation_limited" -eq 159 ] || fail "the host-limited mutation inventory is incomplete"
fi

echo
if [ "$failed" -eq 0 ]; then
  echo "== THE NATIVE AMD64 CODEGEN CHECKS PASS"
  exit 0
fi
echo "== SOME NATIVE AMD64 CODEGEN CHECKS FAILED"
exit 1

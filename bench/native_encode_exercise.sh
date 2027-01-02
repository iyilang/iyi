#!/usr/bin/env bash
# The aarch64 encoder gate (SPEC 2.2 step 6, SPEC 3.8). Every MIR form the selector can produce is encoded by
# src/compiler/native/aarch64/encode.iyi and compared with the bytes and relocation kinds the Crystal-hosted
# compiler's LLVM assembler gives the same instruction text, read back through C1's Mach-O reader.
#
#   bench/native_encode_exercise.sh
#
# The oracle is one naked function holding every form in table order, bracketed by a marker that no
# compiled code emits (brk #0x7e7e). The hosted compiler gives naked functions no symbol names this slice can
# rely on, so the gate finds the marker in the text section and walks the forms from there: each form's
# bytes must appear at the cursor, and its relocations must match by offset and kind. The `ret` form is
# checked against the return word directly, since a naked body cannot end before its last form.
#
# Built with the hosted compiler's AArch64-Darwin cross target on each native host.
set -u
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
source "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a working python3 or python is required" >&2
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
IYI="$REPO/bench/lib/hosted"
if [ -x "$REPO/.build/iyi.exe" ]; then
  IYI_BINARY="$REPO/.build/iyi.exe"
elif [ -x "$REPO/.build/iyi" ]; then
  IYI_BINARY="$REPO/.build/iyi"
else
  echo "the hosted compiler is not built in .build" >&2
  exit 1
fi
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-encode.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
DRV="$WORK/native_cg$EXE"
revision=$(git rev-parse HEAD) || exit 1
printf 'revision: %s\nhosted compiler launcher: %s\nhosted compiler binary: %s\n' \
  "$revision" "$(native_path "$IYI")" "$(native_path "$IYI_BINARY")"
if ! "$PY" - "$(native_path "$IYI_BINARY")" <<'PY'
import hashlib, sys
from pathlib import Path
print(f"hosted compiler sha256: {hashlib.sha256(Path(sys.argv[1]).read_bytes()).hexdigest()}")
PY
then
  echo "cannot identify the hosted compiler" >&2
  exit 1
fi
printf 'Python: %s\n' "$(command -v "$PY")"
"$PY" --version || exit 1

failed=0
fail() { echo "FAIL: $*"; failed=1; }
. "$REPO/bench/lib/mutation.sh"

echo "== 1. build the driver with the hosted compiler"
if ! "$IYI" build -o "$(native_path "$DRV")" "$(native_path "$REPO/src/compiler/tools/native_cg.iyi")" >"$WORK/build.log" 2>&1 || [ ! -f "$DRV" ]; then
  tail -20 "$WORK/build.log"
  fail "the driver does not build"
  exit 1
fi

echo "== 2. the encoder's table of forms"
if ! "$DRV" forms >"$WORK/forms.tsv" || [ ! -s "$WORK/forms.tsv" ]; then
  fail "native_cg forms failed or returned an empty table"
  exit 1
fi
echo "forms: $(wc -l <"$WORK/forms.tsv" | tr -d ' ')"
while IFS= read -r form; do
  if ! awk -F '\t' -v form="$form" '$1 == form { found = 1 } END { exit !found }' "$WORK/forms.tsv"; then
    fail "missing encoder form: $form"
  fi
done <<'FORMS'
cmn x1, #42
orr x0, x1, #0xf0
eor x0, x1, #0x5555555555555555
lsl x0, x1, #7
lsr x0, x1, #17
asr x0, x1, #63
cbz x1, .
cbnz x1, .
tbz x1, #5, .
tbnz x1, #63, .
ldr x1, [x2, x3, lsl #3]
ldr w1, [x2, x3, lsl #2]
ldrh w1, [x2, x3, lsl #1]
ldrb w1, [x2, x3]
ldrsw x1, [x2, x3, lsl #2]
ldrsh x1, [x2, x3, lsl #1]
ldrsb x1, [x2, x3]
ldr d1, [x2, x3, lsl #3]
ldr s1, [x2, x3, lsl #2]
str x1, [x2, x3, lsl #3]
str w1, [x2, x3, lsl #2]
strh w1, [x2, x3, lsl #1]
strb w1, [x2, x3]
str d1, [x2, x3, lsl #3]
str s1, [x2, x3, lsl #2]
madd x0, x1, x2, x3
neg x0, x1
ldp x1, x3, [x2, #-16]
ldp w1, w3, [x2, #8]
ldpsw x1, x3, [x2, #-256]
ldpsw x1, x3, [x2, #252]
ldp d1, d3, [x2, #16]
ldp s1, s3, [x2]
stp x1, x3, [x2, #-16]
stp w1, w3, [x2, #8]
stp d1, d3, [x2, #16]
stp s1, s3, [x2]
adds x0, x1, x2
subs x0, x1, x2
adds w0, w1, w2
subs w0, w1, w2
adds x0, x1, #4095
subs x0, x1, #42
adds w0, w1, #42
subs w0, w1, #4095
movn x0, #0
movn x0, #1 ; movk x0, #0xfffe, lsl #16
ldursw x1, [x2, #-4]
ldur x1, [x2, #255]
ldursb x1, [x2, #-256]
stur x1, [x2, #-8]
movn x16, #256 ; add x16, x2, x16 ; ldr x1, [x16]
fmov d5, #1.0
fmov d5, #-0.125
fmov s6, #31.0
movi d7, #0
FORMS

echo "== 3. the oracle: every form in one naked function, built by the hosted compiler"
if ! "$PY" - "$(native_path "$WORK")" <<'PY'
import sys
work = sys.argv[1]
with open(f"{work}/forms.tsv", encoding="utf-8") as f:
    rows = [line.rstrip("\n").split("\t") for line in f if line.strip()]
body = ["brk #0x7e7e"]
for row in rows:
    if row[0] == "ret":
        continue
    body += [part.strip() for part in row[0].split(" ; ")]
body.append("ret")
lines = ['@[Unsafe("the oracle: one naked function holds every encoded form, for the encoder gate")]',
         "module encode_oracle", "", "@[Naked]", "def oracle_forms : Nil",
         "  asm(\"" + "\n       ".join(body) + "\" :::: \"volatile\")", "end", "",
         "oracle_forms"]
with open(f"{work}/oracle.iyi", "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(lines) + "\n")
PY
then
  fail "cannot generate the encoder oracle"
  exit 1
fi
if ! "$IYI" build --cross-compile --target aarch64-apple-darwin -o "$(native_path "$WORK/oracle.o")" "$(native_path "$WORK/oracle.iyi")" >"$WORK/oracle.log" 2>&1; then
  tail -20 "$WORK/oracle.log"
  fail "the oracle does not build"
  exit 1
fi

echo "== 4. read the oracle's bytes and relocations back, then compare"
if ! "$DRV" bytes "$(native_path "$WORK/oracle.o")" >"$WORK/oracle.tsv"; then
  fail "native_cg bytes failed"
  exit 1
fi
"$PY" - "$(native_path "$WORK")" <<'PY' || failed=1
import sys
work = sys.argv[1]
MARKER = "c0cf2fd4"   # brk #0x7e7e
RET = "c0035fd6"      # 0xd65f03c0, the return word

text = None
relocs = []
with open(f"{work}/oracle.tsv") as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if parts[0] == "section" and text is None and MARKER in parts[2]:
            text = parts[2]
            section = int(parts[1])
        elif parts[0] == "reloc" and text is not None:
            relocs.append((int(parts[1]), int(parts[2]), parts[3]))
if text is None:
    print("the oracle's marker is not in the text section")
    sys.exit(1)
relocs = [(off, kind) for (sec, off, kind) in relocs if sec == section]

pos = text.find(MARKER)
if text.find(MARKER, pos + 8) != -1:
    print("the marker occurs more than once; the gate cannot place the forms")
    sys.exit(1)
cursor = pos + len(MARKER)          # hex digits
with open(f"{work}/forms.tsv") as f:
    rows = [line.rstrip("\n").split("\t") for line in f if line.strip()]

compared = 0
bad = 0
for row in rows:
    asm, ours_hex = row[0], row[1]
    ours_relocs = sorted(r for r in (row[2] if len(row) > 2 else "").split(",") if r)
    if asm == "ret":
        if ours_hex == RET:
            compared += 1
        else:
            bad += 1
            print(f"MISMATCH ret: encoder {ours_hex}")
        continue
    if text[cursor:cursor + len(ours_hex)] != ours_hex:
        bad += 1
        print(f"MISMATCH {asm}")
        print(f"  encoder: {ours_hex}")
        print(f"  oracle:  {text[cursor:cursor + len(ours_hex)]}")
        break    # the walk has lost its place; later forms cannot be trusted
    start = cursor // 2
    end = start + len(ours_hex) // 2
    oracle_relocs = sorted(f"{off - start}:{kind}" for (off, kind) in relocs if start <= off < end)
    if sorted(ours_relocs) != oracle_relocs:
        bad += 1
        print(f"MISMATCH relocations {asm}: encoder {ours_relocs} oracle {oracle_relocs}")
        break
    cursor += len(ours_hex)
    compared += 1

print(f"compared {compared} of {len(rows)} forms against the oracle")
if bad or not rows or compared != len(rows):
    sys.exit(1)
PY

echo "== 5. mutation: movn choice changes the assembler-checked bytes"
check_movn_mutant() {
  local mutant="$WORK/native_cg.movn$EXE" expected actual
  if ! "$IYI" build -o "$(native_path "$mutant")" "$(native_path "$REPO/src/compiler/tools/native_cg.iyi")" >"$WORK/movn-mutant.log" 2>&1; then
    cat "$WORK/movn-mutant.log"
    return 2
  fi
  "$mutant" forms >"$WORK/movn-mutant.tsv" || return 2
  expected=$(awk -F '\t' '$1 == "movz x0, #0x1234" { print $2; exit }' "$WORK/forms.tsv")
  actual=$(awk -F '\t' '$1 == "movz x0, #0x1234" { print $2; exit }' "$WORK/movn-mutant.tsv")
  [ -n "$expected" ] && [ -n "$actual" ] || return 2
  if [ "$expected" != "$actual" ]; then
    echo "decisive: positive movz form no longer matches the hosted assembler"
    return 1
  fi
  return 0
}
if ! prove_mutation "n1 movn: choose the less common fill" src/compiler/native/aarch64/encode.iyi \
  '    use_movn = ones > zeros # n1-movn-choice' '    use_movn = ones < zeros # n1-movn-choice' -- check_movn_mutant; then
  fail "movn choice mutation was not caught"
fi

echo
if [ "$failed" -eq 0 ]; then
  echo "== THE ENCODER MATCHES THE ORACLE"
  exit 0
fi
echo "== THE ENCODER GATE FAILED"
exit 1

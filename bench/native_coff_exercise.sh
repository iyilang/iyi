#!/usr/bin/env bash
# The native COFF object gate, on each supported host.
#
# The hosted compiler writes the object corpus for x86_64-windows-msvc on any host, so every host runs the same
# checks of the reader and the writer (src/compiler/native/obj/coff.iyi):
#   - each object is read, written and read again, and the two reads are equal;
#   - llvm-readobj lists the same sections, symbols and relocations for the object and for what was written;
#   - the reader's own listing is llvm-readobj's listing of the object, with each relocation's addend read from
#     the object's bytes (fixtures/native_coff/listing.py);
#   - the same for objects clang writes from C (fixtures/native_coff/shapes.c): weak externals, COMDAT sections,
#     a long section name;
#   - an object whose displacement relocations are respelled as REL32_1 to REL32_5 reads as the same object;
#   - the objects the writer builds from a model alone (obj_coff stub, comdat, probe) are ones llvm-readobj lists,
#     COMDAT selections and a section-relative relocation among them;
#   - a file that is not a well-formed x86_64 COFF object is refused by name: a truncated one, another machine's,
#     a bigobj, and one copy of a small sound object per refusal the reader has (fixtures/native_coff/malformed.py).
# The comparisons with llvm-readobj and the clang objects are said to be host-limited where the tool is missing.
# Ten source mutations (eight where there is no llvm-readobj) must each build and then be caught, and a patch
# that changes nothing stops the gate.
# The linker these objects feed has its own gate, bench/native_pe_exercise.sh.

set -uo pipefail

if [ "$#" -ne 0 ]; then
  echo "usage: bash bench/native_coff_exercise.sh" >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 1
cd "$root" || exit 1
. "$root/bench/lib/host.sh" || exit 1
. "$root/bench/lib/mutation.sh" || exit 1
. "$root/bench/lib/native_pe.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  host_limited "the COFF listing comparisons and provenance require Python"
  exit 1
fi
export IYI_PATH="$(native_path "$root/src")"

HOSTED_COMPILER="$root/bench/lib/hosted"
obj_src=src/compiler/tools/obj_coff.iyi
coff_src=src/compiler/native/obj/coff.iyi
listing=bench/fixtures/native_coff/listing.py

work="$(mktemp -d "${TMPDIR:-/tmp}/native_coff.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

failures=0
fail() {
  echo "   $*"
  failures=$((failures + 1))
}

head="$(git rev-parse HEAD)" || exit 1
if [ -x "$root/.build/iyi.exe" ]; then
  iyi_binary="$root/.build/iyi.exe"
elif [ -x "$root/.build/iyi" ]; then
  iyi_binary="$root/.build/iyi"
else
  echo "iyi is not built in .build" >&2
  exit 1
fi
printf 'revision: %s\ncompiler binary: %s\n' "$head" "$(native_path "$iyi_binary")"
"$PY" -c 'import hashlib, pathlib, sys; print("compiler sha256:", hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())' "$(native_path "$iyi_binary")" || exit 1
pe_find_tools
[ -n "$clang_tool" ] || host_limited "clang is unavailable; the objects it writes from C are not read"

echo "== 1. build the driver from the source"
if ! pe_build_driver obj_coff "$obj_src" "$work/bin"; then
  echo "   obj_coff does not build:"
  tail -n 20 "$work/bin/obj_coff.build"
  echo "== SOME NATIVE_COFF CHECKS FAILED"
  exit 1
fi
echo "   obj_coff built"

# round_trip TOOL OBJECT PREFIX: the tool reads, writes and reads again; PREFIX.rt.obj is what it wrote.
round_trip() {
  "$1" "$(native_path "$2")" "$(native_path "$3.rt.obj")" >"$3.rt.log" 2>&1 && grep -q "^ROUNDTRIP EQUAL" "$3.rt.log"
}

# same_listing OBJECT PREFIX: llvm-readobj lists the object and what was written from it alike.
same_listing() {
  pe_readobj_listing "$1" >"$2.original.list" && pe_readobj_listing "$2.rt.obj" >"$2.roundtrip.list" &&
    grep -q '^Symbols \[' "$2.original.list" && diff "$2.original.list" "$2.roundtrip.list" >"$2.listing.diff"
}

# own_listing TOOL OBJECT PREFIX: the reader's listing is llvm-readobj's, with the addends the object's bytes hold.
own_listing() {
  "$readobj_tool" --sections --symbols --relocs "$(native_path "$2")" >"$3.readobj" 2>&1 || return 1
  "$PY" "$(native_path "$root/$listing")" "$(native_path "$2")" "$(native_path "$3.readobj")" | tr -d '\r' >"$3.oracle"
  [ "${PIPESTATUS[0]}" -eq 0 ] || return 1
  "$1" list "$(native_path "$2")" 2>"$3.list.err" | tr -d '\r' >"$3.ours"
  [ "${PIPESTATUS[0]}" -eq 0 ] || return 1
  diff "$3.oracle" "$3.ours" >"$3.own.diff"
}

# check_object TOOL OBJECT PREFIX: every check the host can run on one object. Prints the first one that fails.
check_object() {
  if ! round_trip "$1" "$2" "$3"; then
    echo "decisive: the round trip is not equal: $(grep -m 1 -e 'panic' -e 'rror' "$3.rt.log" | tr -d '\r' | sed 's/^iyi: panic: //' | cut -c 1-300)"
    return 1
  fi
  [ -n "$readobj_tool" ] || return 0
  if ! same_listing "$2" "$3"; then
    echo "decisive: llvm-readobj lists the rewritten object differently: $(grep -m 2 '^[<>]' "$3.listing.diff" | tr -d '\r' | tr '\n' ' ' | cut -c 1-300)"
    return 1
  fi
  if ! own_listing "$1" "$2" "$3"; then
    echo "decisive: the reader's listing is not llvm-readobj's: $(grep -m 2 '^[<>]' "$3.own.diff" 2>/dev/null | tr '\n' ' ' | cut -c 1-300)"
    return 1
  fi
}

echo "== 2. object round trip and listings, the hosted corpus"
pe_build_corpus "$work/obj"
: >"$work/coverage.txt"
ok=0
while IFS= read -r name; do
  if check_object "$work/bin/obj_coff$EXE" "$work/obj/$name.obj" "$work/obj/$name" >"$work/obj/$name.check" 2>&1; then
    grep '^reloc ' "$work/obj/$name.rt.log" | tr -d '\r' >>"$work/coverage.txt"
    ok=$((ok + 1))
  else
    fail "$name: $(sed 's/^decisive: //' "$work/obj/$name.check" | head -n 1)"
  fi
done <"$work/obj/manifest"
total="$(wc -l <"$work/obj/manifest" | tr -d ' ')"
if [ -n "$readobj_tool" ]; then
  echo "   $ok of $total objects: round trip equal, llvm-readobj listing equal, reader's listing equal to llvm-readobj's"
else
  echo "   $ok of $total objects: round trip equal; listings not compared"
fi
[ "$ok" -gt 0 ] || fail "no corpus object passed"
echo "   relocation coverage (zero counts included)"
awk '{ count[$2] += $3 } END { for (k in count) print k, count[k] }' "$work/coverage.txt" | sort |
  while read -r kind count; do
    echo "     $kind $count"
  done
for kind in Abs64 CoffAddr32Nb PcRel32 X86Branch32 CoffSection CoffSecRel32; do
  awk -v kind="$kind" '$2 == kind { sum += $3 } END { exit !(sum > 0) }' "$work/coverage.txt" ||
    fail "the corpus has no $kind relocation, so the kind is not covered"
done

echo "== 3. objects clang writes from C"
mkdir -p "$work/c"
if [ -n "$clang_tool" ]; then
  c_ok=0
  for variant in plain sections; do
    object="$work/c/shapes_$variant.obj"
    flags=()
    [ "$variant" = plain ] || flags=(-ffunction-sections -fdata-sections)
    if ! pe_c_object "$root/bench/fixtures/native_coff/shapes.c" "$object" ${flags[@]+"${flags[@]}"}; then
      fail "clang does not compile shapes.c ($variant): $(head -n 1 "$object.clang")"
      continue
    fi
    if check_object "$work/bin/obj_coff$EXE" "$object" "$work/c/shapes_$variant" >"$work/c/$variant.check" 2>&1; then
      c_ok=$((c_ok + 1))
    else
      fail "shapes.c ($variant): $(sed 's/^decisive: //' "$work/c/$variant.check" | head -n 1)"
    fi
  done
  if [ -n "$readobj_tool" ]; then
    grep -q ' class 105 linked ' "$work/c/shapes_plain.ours" || fail "shapes.c has no weak external, so the record is not covered"
    grep -q '^section [0-9]* \.shapes_long_section_name ' "$work/c/shapes_plain.ours" || fail "shapes.c has no long section name"
    awk '/^symbol / && / selection [1-9]/ { found = 1 } END { exit !found }' "$work/c/shapes_sections.ours" ||
      fail "shapes.c with a section per function has no COMDAT selection, so the record is not covered"
  fi
  echo "   $c_ok of 2 objects from shapes.c: weak externals, a long section name and COMDAT selections read and written back"
else
  echo "   not run without clang"
fi

echo "== 4. REL32_1 to REL32_5 name the same places as REL32"
"$work/bin/obj_coff$EXE" list "$(native_path "$work/obj/hello.obj")" 2>&1 | tr -d '\r' >"$work/hello.ours"
if "$PY" "$(native_path "$root/$listing")" --respell 7 "$(native_path "$work/obj/hello.obj")" "$(native_path "$work/respelled.obj")" >"$work/respell.log" 2>&1 &&
   ! cmp -s "$work/obj/hello.obj" "$work/respelled.obj" &&
   "$work/bin/obj_coff$EXE" list "$(native_path "$work/respelled.obj")" 2>&1 | tr -d '\r' >"$work/respelled.ours" &&
   cmp -s "$work/hello.ours" "$work/respelled.ours" && [ -s "$work/hello.ours" ]; then
  echo "   hello: $(tr -d '\r' <"$work/respell.log"); the reader lists the same object"
else
  fail "hello with respelled displacement relocations does not read as the same object: $(tail -n 1 "$work/respell.log")"
fi

echo "== 5. the writer, from a model the reader did not build"
if "$work/bin/obj_coff$EXE" stub "$(native_path "$work/stub.obj")" >"$work/stub.log" 2>&1 &&
   check_object "$work/bin/obj_coff$EXE" "$work/stub.obj" "$work/stub" >"$work/stub.check" 2>&1; then
  echo "   $(tr -d '\r' <"$work/stub.log" | sed "s|$(native_path "$work")/||")"
  if [ -n "$readobj_tool" ]; then
    for want in 'reloc 1 .text 10 IMAGE_REL_AMD64_REL32 GetStdHandle (2) addend -4' \
                'reloc 1 .text 20 IMAGE_REL_AMD64_REL32 iyi_stub_message (1) addend -4' \
                'reloc 1 .text 55 IMAGE_REL_AMD64_REL32 fflush (5) addend -4' \
                'section 2 .rdata size 35 relocs 0 characteristics 1074790464'; do
      grep -qxF "$want" "$work/stub.oracle" || fail "llvm-readobj does not list the hand-assembled object's '$want'"
    done
    echo "   llvm-readobj lists its sections, symbols and relocations as the model states them"
  fi
else
  fail "the hand-assembled object is not written, or does not read back: $(cat "$work/stub.log" "$work/stub.check" 2>/dev/null | head -n 2 | tr '\n' ' ')"
fi
# The linker gate's fixture objects: a COMDAT section with an associated one, and a thread-local with a
# section-relative reference and an absolute one.
if "$work/bin/obj_coff$EXE" comdat "$(native_path "$work/comdat.obj")" 6 24 178 212 >"$work/comdat.log" 2>&1 &&
   check_object "$work/bin/obj_coff$EXE" "$work/comdat.obj" "$work/comdat" >"$work/comdat.check" 2>&1 &&
   "$work/bin/obj_coff$EXE" probe "$(native_path "$work/probe.obj")" a 16 >"$work/probe.log" 2>&1 &&
   check_object "$work/bin/obj_coff$EXE" "$work/probe.obj" "$work/probe" >"$work/probe.check" 2>&1; then
  if [ -n "$readobj_tool" ]; then
    for want in 'symbol 0 .rdata value 0 section 1 type 0 class 3 length 24 relocs 0 checksum 0 number 1 selection 6' \
                'symbol 3 .rdata value 0 section 2 type 0 class 3 length 8 relocs 0 checksum 0 number 1 selection 5'; do
      grep -qxF "$want" "$work/comdat.oracle" || fail "llvm-readobj does not list the COMDAT object's '$want'"
    done
    for want in 'section 1 .tls$ size 8 relocs 0 characteristics 3226468416' \
                'reloc 2 .rdata 8 IMAGE_REL_AMD64_SECREL iyi_probe_tls_a (0) addend 0' \
                'reloc 3 .data 8 IMAGE_REL_AMD64_ADDR64 __ImageBase (1) addend 0'; do
      grep -qxF "$want" "$work/probe.oracle" || fail "llvm-readobj does not list the probe object's '$want'"
    done
    echo "   a COMDAT object and a probe object: selections 6 and 5, a 16-byte-aligned .tls\$, SECREL and ADDR64 as the model states them"
  else
    echo "   a COMDAT object and a probe object read back equal"
  fi
else
  fail "a fixture object is not written, or does not read back: $(cat "$work/comdat.log" "$work/comdat.check" "$work/probe.log" "$work/probe.check" 2>/dev/null | grep -m 1 -e decisive -e panic | cut -c 1-300)"
fi

echo "== 6. files that are not well-formed x86_64 COFF objects are refused by name"
# refuse TOOL LABEL FILE MESSAGE: the tool exits non-zero and its message names the reason. Prints a failure.
refuse() {
  if "$1" "$(native_path "$3")" "$(native_path "$work/refused.obj")" >"$work/refuse.log" 2>&1; then
    echo "decisive: $2 was read as an object"
    return 1
  fi
  if ! grep -qF "$4" "$work/refuse.log"; then
    echo "decisive: $2 was refused without saying '$4': $(grep -m 1 -e panic -e rror "$work/refuse.log" | tr -d '\r' | sed 's/^iyi: panic: //' | cut -c 1-200)"
    return 1
  fi
}
# refusal_cases TOOL: every malformed file, each with the reason it must be refused for. Prints each failure and
# the number refused.
refusal_cases() {
  local file what message refused=0 failed=0
  refuse "$1" "a truncated object" "$work/truncated.obj" "runs past the end of the file" && refused=$((refused + 1)) || failed=1
  refuse "$1" "an arm64 object" "$work/arm64.obj" "is not x86_64" && refused=$((refused + 1)) || failed=1
  refuse "$1" "a bigobj object" "$work/bigobj.obj" "an import record or a bigobj object" && refused=$((refused + 1)) || failed=1
  refuse "$1" "a relocation type with no kind" "$work/unknown_type.obj" "has type 13, which the reader does not take" && refused=$((refused + 1)) || failed=1
  while IFS=$'\t' read -r file what message; do
    refuse "$1" "$what" "$work/malformed/$file" "$message" && refused=$((refused + 1)) || failed=1
  done <"$work/malformed/cases.tsv"
  echo "refused $refused"
  return "$failed"
}
head -c 1000 "$work/obj/hello.obj" >"$work/truncated.obj"
"$PY" - "$(native_path "$work/obj/hello.obj")" "$(native_path "$work")" <<'PY' || fail "the malformed objects could not be written"
import pathlib
import struct
import sys
data = bytearray(pathlib.Path(sys.argv[1]).read_bytes())
out = pathlib.Path(sys.argv[2])
arm = bytearray(data)
struct.pack_into("<H", arm, 0, 0xAA64)
(out / "arm64.obj").write_bytes(arm)
(out / "bigobj.obj").write_bytes(struct.pack("<HHHH", 0, 0xFFFF, 2, 0x8664) + bytes(64))
# The first relocation of .text, given a type the reader has no kind for (IMAGE_REL_AMD64_TOKEN).
unknown = bytearray(data)
reloc = struct.unpack_from("<I", unknown, 20 + 24)[0]
struct.pack_into("<H", unknown, reloc + 8, 13)
(out / "unknown_type.obj").write_bytes(unknown)
PY
refusals_baseline=0
if ! "$PY" "$(native_path "$root/bench/fixtures/native_coff/malformed.py")" "$(native_path "$work/malformed")" >"$work/malformed.log" 2>&1; then
  fail "the malformed copies could not be written: $(tail -n 1 "$work/malformed.log")"
elif ! check_object "$work/bin/obj_coff$EXE" "$work/malformed/sound.obj" "$work/malformed/sound" >"$work/malformed.check" 2>&1; then
  fail "the sound object the malformed copies are made from does not read: $(sed 's/^decisive: //' "$work/malformed.check" | head -n 1)"
elif refusal_cases "$work/bin/obj_coff$EXE" >"$work/refusals.log" 2>&1; then
  echo "   the sound object reads; $(sed -n 's/^refused //p' "$work/refusals.log") files refused, each with its reason: a truncated object, another machine's, a bigobj,"
  echo "     an unknown relocation type, and $(wc -l <"$work/malformed/cases.tsv" | tr -d ' ') copies of the sound object with one field wrong"
  refusals_baseline=1
else
  while IFS= read -r line; do fail "${line#decisive: }"; done < <(grep '^decisive: ' "$work/refusals.log")
fi

echo "== 7. mutation proofs"
# A mutant counts only once it builds; the check then answers 1 when the mutation is seen and 0 when it is not.
mutant_object() {
  if ! pe_build_driver obj_coff "$obj_src" "$work/mut"; then
    echo "INVALID MUTANT: obj_coff does not build"
    tail -n 5 "$work/mut/obj_coff.build"
    return 2
  fi
  if check_object "$work/mut/obj_coff$EXE" "$1" "$work/mut/object"; then
    return 0
  fi
  return 1
}
mutate() {
  local label="$1" old="$2" new="$3" object="$4"
  if ! check_object "$work/bin/obj_coff$EXE" "$object" "$work/mut-baseline" >"$work/mut-baseline.log" 2>&1; then
    fail "baseline failed, so '$label' was not run: $(head -n 1 "$work/mut-baseline.log")"
    return
  fi
  prove_mutation "$label" "$coff_src" "$old" "$new" -- mutant_object "$object" || fail "mutation was not caught: $label"
}
mutant_refusals() {
  if ! pe_build_driver obj_coff "$obj_src" "$work/mut"; then
    echo "INVALID MUTANT: obj_coff does not build"
    tail -n 5 "$work/mut/obj_coff.build"
    return 2
  fi
  refusal_cases "$work/mut/obj_coff$EXE" && return 0
  return 1
}
mkdir -p "$work/mut"
if [ "$refusals_baseline" = 1 ]; then
  prove_mutation "a section's relocations are read from the start of the file when it names no place for them" "$coff_src" \
    'if rel_count > 0_i64 && rel_ptr == 0_i64' 'if rel_count > 0_i64 && rel_ptr < 0_i64' -- mutant_refusals ||
    fail "mutation was not caught: a zero relocation pointer"
  prove_mutation "a section's bytes are read from the start of the file when it names no place for them" "$coff_src" \
    'if raw_size > 0_i64 && raw_ptr == 0_i64' 'if raw_size > 0_i64 && raw_ptr < 0_i64' -- mutant_refusals ||
    fail "mutation was not caught: a zero data pointer"
else
  fail "baseline refusals failed; two mutations were not run"
fi
mutate "the writer drops the addend it stores in a relocation's field" \
  'poke(@sec_off[k] + reloc.offset, stored, width)' 'poke(@sec_off[k] + reloc.offset, 0_i64, width)' "$work/obj/hello.obj"
mutate "the writer numbers a relocation's symbol without counting auxiliary records" \
  'poke(at + 4_i64, @raw_index[reloc.symbol], 4)' 'poke(at + 4_i64, reloc.symbol.to_i64, 4)' "$work/obj/hello.obj"
# The port's objects state no section checksum: the hosted compiler's object of hello does.
"$HOSTED_COMPILER" build --cross-compile --target "$PE_TARGET" -o "$(native_path "$work/obj/hosted_hello.obj")" \
  "$(native_path "$root/samples/iyi/hello.iyi")" >"$work/obj/hosted_hello.log" 2>&1 ||
  fail "no recorded hosted object of hello: $(head -n 1 "$work/obj/hosted_hello.log")"
mutate "the writer leaves a section definition's checksum out" \
  'poke(aux + 8_i64, sym.desc.unsafe_shr(CoffConst::DESC_AUX_SHIFT) & CoffConst::WORD_MASK, 4)' 'poke(aux + 8_i64, 0_i64, 4)' "$work/obj/hosted_hello.obj"
mutate "the writer states a section's alignment one power of two too high" \
  'return n.unsafe_shl(CoffConst::SCN_ALIGN_SHIFT) if a == align' 'return (n + 1_i64).unsafe_shl(CoffConst::SCN_ALIGN_SHIFT) if a == align' "$work/obj/hello.obj"
mutate "the writer numbers a symbol's section one too high" \
  'poke(at + 12_i64, number, 2)' 'poke(at + 12_i64, number + 1_i64, 2)' "$work/obj/hello.obj"
mutate "the reader takes a section's alignment one power of two too high" \
  '1.unsafe_shl((n - 1_i64).to_i32)' '1.unsafe_shl(n.to_i32)' "$work/obj/hello.obj"
if [ -n "$readobj_tool" ]; then
  # These two change the reader and the writer alike, so the round trip stays equal: only a listing shows them.
  mutate "a displacement's addend is the stored value, not the stored value less 4" \
    'return 4_i64 if kind == RelocKind::PcRel32 || kind == RelocKind::X86Branch32' 'return 0_i64 if kind == RelocKind::PcRel32 || kind == RelocKind::X86Branch32' "$work/obj/hello.obj"
  mutate "a section-relative relocation is read as an image-relative one" \
    'kind = RelocKind::CoffSecRel32' 'kind = RelocKind::CoffAddr32Nb' "$work/obj/hello.obj"
else
  echo "   two mutations that only a listing shows are not run: llvm-readobj unavailable"
fi

if [ "$failures" -eq 0 ]; then
  echo "== AVAILABLE NATIVE_COFF CHECKS PASSED; see host-limited lines for remaining coverage"
  exit 0
fi
echo "== SOME NATIVE_COFF CHECKS FAILED"
exit 1

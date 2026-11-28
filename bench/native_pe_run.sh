#!/usr/bin/env bash
# The native PE linker gate, on each supported host.
#
# The own linker (src/compiler/native/link/pe_exe.iyi) is a function of its input objects, and the hosted compiler
# writes those for x86_64-windows-msvc on any host, so every host links the corpus and checks what it can read:
#   - each program's object links with the start code's object (rt/start_windows_x86_64.ir, compiled through the
#     LLVM bridge and llc or clang) into an image that passes structural inspection (fixtures/native_pe/check_pe.py),
#     whose imports are all rows of the linker's table, and that links to the same bytes twice;
#   - llvm-readobj reads each image and reports the sections, imports, base relocations and entry point the
#     inspection found;
#   - the hand-assembled object (obj_coff stub) links alone into an image whose every relocated field is known;
#   - an import no DLL of the floor exports (`__imp_environ`, fixtures/native_obj/extern_globals) is refused by name.
# On a Windows host it also runs them:
#   - the linker's import table is checked against the export directory of each system DLL it names;
#   - each image runs, under a time bound, beside a reference the platform linker (lld-link or link.exe) links from
#     the same object, and the exit status, stdout and stderr must be equal;
#   - two probes are started with command lines of quotes and backslashes: fixtures/native_pe/args_env_probe.iyi
#     reads the line and the environment through kernel32, and fixtures/native_pe/argv_probe.c prints the argv the
#     start code built.
# Elsewhere those are said to be host-limited. Eight source mutations (five where the start code cannot be compiled)
# must each build and then be caught, and a patch that changes nothing stops the gate. The objects' own gate is
# bench/native_coff_exercise.sh.

set -uo pipefail

if [ "$#" -ne 0 ]; then
  echo "usage: bash bench/native_pe_run.sh" >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 1
cd "$root" || exit 1
. "$root/bench/lib/host.sh" || exit 1
. "$root/bench/lib/mutation.sh" || exit 1
. "$root/bench/lib/native_pe.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  host_limited "PE structural checks and provenance require Python"
  exit 1
fi
export IYI_PATH="$(native_path "$root/src")"

HOSTED_COMPILER="$root/bin/iyi"
obj_src=src/compiler/tools/obj_coff.iyi
link_src=src/compiler/tools/link_pe.iyi
exe_src=src/compiler/native/link/pe_exe.iyi
table=src/compiler/native/link/pe_imports.iyi
fixtures=bench/fixtures/native_pe
check="$fixtures/check_pe.py"
entry=__iyi_start

work="$(mktemp -d "${TMPDIR:-/tmp}/native_pe.XXXXXX")" || exit 1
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
  echo "the hosted compiler is not built in .build" >&2
  exit 1
fi
printf 'revision: %s\nhosted compiler binary: %s\n' "$head" "$(native_path "$iyi_binary")"
"$PY" -c 'import hashlib, pathlib, sys; print("hosted compiler sha256:", hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())' "$(native_path "$iyi_binary")" || exit 1
pe_find_tools

inspect() {
  "$PY" "$(native_path "$root/$check")" "$@"
}

echo "== 1. build the drivers from the source"
if ! pe_build_driver obj_coff "$obj_src" "$work/bin" || ! pe_build_driver link_pe "$link_src" "$work/bin"; then
  echo "   a driver does not build:"
  tail -n 20 "$work/bin/obj_coff.build" "$work/bin/link_pe.build" 2>/dev/null
  echo "== SOME NATIVE_PE CHECKS FAILED"
  exit 1
fi
echo "   obj_coff and link_pe built"

echo "== 2. the hand-assembled object, linked alone"
# stub_image LINKER DIR: links the hand-assembled object with LINKER and inspects it. Prints the first failure.
stub_image() {
  mkdir -p "$2"
  if ! "$work/bin/obj_coff$EXE" stub "$(native_path "$2/stub.obj")" >"$2/stub.log" 2>&1 ||
     ! "$1" link "$(native_path "$2/stub.exe")" iyi_stub_entry "$(native_path "$2/stub.obj")" >"$2/stub.link" 2>&1; then
    echo "decisive: the hand-assembled object does not link: $(cat "$2/stub.log" "$2/stub.link" | grep -m 1 -e panic -e rror | cut -c 1-300)"
    return 1
  fi
  inspect "$(native_path "$2/stub.exe")" --stub --table "$(native_path "$root/$table")"
}
if stub_image "$work/bin/link_pe$EXE" "$work/stub" >"$work/stub.check" 2>&1; then
  echo "   $(tail -n 1 "$work/stub.check" | tr -d '\r' | sed "s|$(native_path "$work")/||")"
  echo "   its calls reach the thunks of their imports, and its lea the message"
else
  fail "the hand-assembled image: $(grep -m 1 '^decisive: ' "$work/stub.check" | sed 's/^decisive: //')"
fi

echo "== 3. start code"
if "$work/bin/link_pe$EXE" verify "$(native_path "$root/$PE_START_IR")" >"$work/verify.log" 2>&1; then
  echo "   $(tr -d '\r' <"$work/verify.log" | sed "s|$(native_path "$root")/||")"
else
  fail "$PE_START_IR does not verify: $(grep -m 1 -e panic -e rror "$work/verify.log" | cut -c 1-300)"
fi
start="$work/start.obj"
pe_start_object "$start"
start_status=$?
if [ "$start_status" -eq 0 ]; then
  if "$work/bin/obj_coff$EXE" "$(native_path "$start")" "$(native_path "$work/start.rt.obj")" >"$work/start.rt.log" 2>&1; then
    echo "   iyi-ir and $([ -n "$llc_tool" ] && echo llc || echo clang) compiled it to an object the reader reads and the writer writes back"
  else
    fail "the start code's object does not round trip: $(grep -m 1 -e panic -e rror "$work/start.rt.log" | cut -c 1-300)"
  fi
  for name in __iyi_start __chkstk _fltused '??_7type_info@@6B@'; do
    "$work/bin/obj_coff$EXE" list "$(native_path "$start")" 2>/dev/null | tr -d '\r' |
      awk -v name="$name" '$1 == "symbol" && $3 == name && $7 > 0 && $11 == 2 { found = 1 } END { exit !found }' ||
      fail "the start code's object does not define $name"
  done
else
  start=""
fi

# link_one LINKER OBJECT IMAGE: the start code's object and one program's object.
link_one() {
  "$1" link "$(native_path "$3")" "$entry" "$(native_path "$start")" "$(native_path "$2")" >"$3.link" 2>&1
}

# image_checks LINKER OBJECT PREFIX: link, inspect, and link again to the same bytes. Prints the first failure.
image_checks() {
  if ! link_one "$1" "$2" "$3.exe"; then
    echo "decisive: it does not link: $(grep -m 1 -e panic -e rror "$3.exe.link" | sed 's/^iyi: panic: //' | cut -c 1-300)"
    return 1
  fi
  inspect "$(native_path "$3.exe")" --expect-tls --summary --table "$(native_path "$root/$table")" >"$3.check" 2>&1 || {
    grep -m 1 '^decisive: ' "$3.check" || echo "decisive: the inspection did not run: $(head -n 1 "$3.check")"
    return 1
  }
  if ! link_one "$1" "$2" "$3.again.exe" || ! cmp -s "$3.exe" "$3.again.exe"; then
    echo "decisive: two links of the same objects differ"
    return 1
  fi
  [ -n "$readobj_tool" ] || return 0
  if ! "$readobj_tool" --file-headers --sections --coff-imports --coff-basereloc "$(native_path "$3.exe")" >"$3.readobj" 2>&1 ||
     ! inspect --from-readobj "$(native_path "$3.readobj")" | tr -d '\r' >"$3.readobj.summary" ||
     ! grep -E '^(sections|import|basereloc|entry) ' "$3.check" | tr -d '\r' | diff - "$3.readobj.summary" >"$3.summary.diff"; then
    echo "decisive: llvm-readobj reads the image differently: $(grep -m 2 '^[<>]' "$3.summary.diff" 2>/dev/null | tr '\n' ' ')"
    return 1
  fi
  if grep -q -e 'TimeDateStamp: .*(0x[1-9A-F]' "$3.readobj" || ! grep -q 'IMAGE_SUBSYSTEM_WINDOWS_CUI' "$3.readobj"; then
    echo "decisive: llvm-readobj reports a time stamp, or not the console subsystem"
    return 1
  fi
}

echo "== 4. link and inspect the executable corpus"
pe_build_corpus "$work/obj"
mkdir -p "$work/exe"
: >"$work/linked"
linked=0
refused=0
if [ -n "$start" ]; then
  while IFS= read -r name; do
    if image_checks "$work/bin/link_pe$EXE" "$work/obj/$name.obj" "$work/exe/$name" >"$work/exe/$name.result" 2>&1; then
      linked=$((linked + 1))
      printf '%s\n' "$name" >>"$work/linked"
    elif [ "$name" = extern_globals ] && grep -q 'undefined symbol __imp_environ, referenced from object 1: no object defines it' "$work/exe/$name.exe.link"; then
      refused=$((refused + 1))
      echo "   extern_globals: refused, as it must be: no DLL of the floor exports \`environ\`, and the linker names __imp_environ"
    else
      fail "$name: $(sed 's/^decisive: //' "$work/exe/$name.result" | head -n 1)"
    fi
  done <"$work/obj/manifest"
  total="$(wc -l <"$work/obj/manifest" | tr -d ' ')"
  if [ -n "$readobj_tool" ]; then
    echo "   $linked of $total images linked, inspected, compared with llvm-readobj's reading, and linked again to the same bytes"
  else
    echo "   $linked of $total images linked, inspected, and linked again to the same bytes"
  fi
  [ "$refused" -eq 1 ] || fail "the import nothing exports was not refused by name"
  [ "$linked" -gt 0 ] || fail "no corpus image passed"
  awk '$1 == "import" { seen[$2] = 1 } END { for (dll in seen) n++; exit !(n >= 5) }' "$work"/exe/*.check ||
    fail "the corpus does not import from all five DLLs of the floor, so the import directory's order is not covered"
  echo "   DLLs imported across the corpus: $(awk '$1 == "import" { print $2 }' "$work"/exe/*.check | sort -u | tr '\n' ' ')"
else
  echo "   not run without the start code's object"
fi

echo "== 5. the import table and the system's DLLs"
if [ "$HOST_OS" = windows ]; then
  if "$PY" "$(native_path "$root/$fixtures/check_imports.py")" "$(native_path "$root/$table")" >"$work/imports.log" 2>&1; then
    echo "   $(tail -n 1 "$work/imports.log" | tr -d '\r')"
  else
    fail "the linker's import table is not what this system exports: $(grep -m 1 -e '^decisive: ' -e 'CHECK NOT RUN' "$work/imports.log")"
  fi
else
  host_limited "the export directories the import table is checked against are a Windows system's DLLs"
fi

# A reference: the platform linker, the same object, the libraries the hosted compiler's own link line names.
reference_linker=""
if [ "$HOST_OS" = windows ]; then
  reference_linker="$(pe_resolve_tool "${LLD_LINK:-}" lld-link || true)"
  if [ -z "$reference_linker" ] && command -v cl.exe >/dev/null 2>&1; then
    # MSVC's linker sits beside its compiler. `link` alone, on a POSIX PATH, is another program.
    reference_linker="$(dirname "$(command -v cl.exe)")/link.exe"
    [ -x "$reference_linker" ] || reference_linker=""
  fi
  if [ -z "$reference_linker" ] || [ -z "${LIB:-}" ]; then
    reference_linker=""
    host_limited "no platform linker with the MSVC libraries (lld-link or link.exe, and LIB) to link the references with"
  else
    printf 'reference linker: %s\n' "$(native_path "$reference_linker")"
  fi
fi
# reference_libs BUILD_LOG: the .lib names of the hosted compiler's printed link command.
reference_libs() {
  tr -d '\r' <"$1" | tr ' ' '\n' | grep -i '\.lib$' | grep -v '[/\\]' | sort -u | tr '\n' ' '
}
# link_reference OBJECT IMAGE LIB...
link_reference() {
  local object="$1" image="$2"
  shift 2
  MSYS2_ARG_CONV_EXCL='*' "$reference_linker" /nologo "/out:$(native_path "$image")" /subsystem:console /stack:0x800000 /incremental:no \
    "$(native_path "$object")" "$@" >"$image.link" 2>&1
}
run_image() {
  "$PY" "$(native_path "$root/$fixtures/run_pe.py")" "$(native_path "$1")" "$(native_path "$2")" 30 ${3+"$(native_path "$3")"}
}
# same_run NAME NATIVE REFERENCE: the status, stdout and stderr of two finished runs.
same_run() {
  local native="$(tr -d '\r' <"$2.status")" reference="$(tr -d '\r' <"$3.status")"
  if [ "$native" = timeout ] || [ "$reference" = timeout ]; then
    fail "$1: a native or a reference run exceeded its 30-second bound"
  elif [ "$native" != "$reference" ]; then
    fail "$1: native exit $native, reference exit $reference"
  elif ! cmp -s "$2.err" "$3.err"; then
    fail "$1: stderr differs from the reference"
  elif ! cmp -s "$2.out" "$3.out"; then
    fail "$1: stdout differs from the reference: $(diff "$3.out" "$2.out" | grep -m 2 '^[<>]' | tr -d '\r' | tr '\n' ' ' | cut -c 1-200)"
  else
    return 0
  fi
  return 1
}

echo "== 6. native Windows runtime comparisons"
export IYI_ELF_ENV_PROBE="the-start-code-hands-over-the-environment"
export IYI_PE_ENV_PROBE="kernel32-hands-over-the-environment"
if [ "$HOST_ID" != windows-x86_64 ]; then
  host_limited "running a PE image requires Windows x86_64; the corpus, the probes and the hand-assembled program are not run on $HOST_ID"
elif [ -z "$start" ]; then
  echo "   not run without the start code's object"
else
  # An image is never named as a run's prefix plus .exe: the shell's path conversion answers for `x` with `x.exe`.
  mkdir -p "$work/run" "$work/reference"
  if [ -f "$work/stub/stub.exe" ]; then
    run_image "$work/stub/stub.exe" "$work/run/stub"
    if [ "$(tr -d '\r' <"$work/run/stub.status")" = 7 ] && cmp -s "$work/run/stub.out" "$root/$fixtures/stub.expected" && [ ! -s "$work/run/stub.err" ]; then
      echo "   the hand-assembled program: exit 7 and its one line, with no start code and no C runtime"
    else
      fail "the hand-assembled program: exit $(tr -d '\r' <"$work/run/stub.status"), stdout $(head -c 80 "$work/run/stub.out")"
    fi
  fi
  ran=0
  if [ -n "$reference_linker" ]; then
    while IFS= read -r name; do
      # shellcheck disable=SC2046
      if ! link_reference "$work/obj/$name.obj" "$work/reference/$name.exe" $(reference_libs "$work/obj/$name.build"); then
        fail "$name: the reference does not link: $(head -n 1 "$work/reference/$name.exe.link" | tr -d '\r')"
        continue
      fi
      tails=""
      [ "$name" != args_env_probe ] || tails="$root/$fixtures/command_tails.txt"
      run_image "$work/reference/$name.exe" "$work/run/$name.reference" ${tails:+"$tails"}
      run_image "$work/exe/$name.exe" "$work/run/$name.native" ${tails:+"$tails"}
      ran=$((ran + 1))
      if [ "$name" = addr_main ]; then
        # Windows moves an image once per boot, not per run: the address of `main` is compared with the base the
        # image was linked at, not with a second run's.
        if "$PY" -c 'import sys; a = int(open(sys.argv[1]).read().split()[0]); sys.exit(0x140000000 <= a < 0x180000000)' "$(native_path "$work/run/$name.native.out")" &&
           [ "$(tr -d '\r' <"$work/run/$name.native.status")" = 0 ] && [ "$(tr -d '\r' <"$work/run/$name.reference.status")" = 0 ]; then
          echo "   addr_main: the loader moved the image from the base it was linked at, and main ran at its new address"
        else
          fail "addr_main: the native image did not run moved from its link-time base"
        fi
      elif same_run "$name" "$work/run/$name.native" "$work/run/$name.reference"; then
        echo "   $name: native and reference execution matched"
      fi
    done <"$work/linked"
    [ "$ran" -gt 0 ] || fail "no corpus executable ran"
    echo "   $ran corpus programs executed on $HOST_ID"
    grep -q 'kernel32-hands-over-the-environment' "$work/run/args_env_probe.native.out" 2>/dev/null &&
      grep -q 'args: \["quoted \\"inner\\" text", "after"\]' "$work/run/args_env_probe.native.out" ||
      fail "args_env_probe did not print the environment variable and a quoted argument"
    if [ -n "$clang_tool" ]; then
      probe="$work/run/argv_probe"
      if pe_c_object "$root/$fixtures/argv_probe.c" "$probe.obj" &&
         link_one "$work/bin/link_pe$EXE" "$probe.obj" "$work/exe/argv_probe.exe" &&
         inspect "$(native_path "$work/exe/argv_probe.exe")" --expect-tls --table "$(native_path "$root/$table")" >"$probe.check" 2>&1 &&
         link_reference "$probe.obj" "$work/reference/argv_probe.exe" msvcrt.lib ucrt.lib vcruntime.lib kernel32.lib; then
        run_image "$work/exe/argv_probe.exe" "$probe.native" "$root/$fixtures/command_tails.txt"
        run_image "$work/reference/argv_probe.exe" "$probe.reference" "$root/$fixtures/command_tails.txt"
        if same_run argv_probe "$probe.native" "$probe.reference"; then
          if grep -qxF '[quoted "inner" text]' <(tr -d '\r' <"$probe.native.out") && grep -q '^status 24$' <(tr -d '\r' <"$probe.native.out"); then
            echo "   argv_probe: the start code's argv is the C runtime's for $(grep -c '^== command line' "$probe.native.out") command lines, and __chkstk, _fltused, the TLS block and a weak function worked"
          else
            fail "argv_probe ran equal to its reference but did not print the expected argument or status"
          fi
        fi
      else
        fail "argv_probe does not compile, link or pass inspection: $(cat "$probe.obj.clang" "$work/exe/argv_probe.exe.link" "$probe.check" "$work/reference/argv_probe.exe.link" 2>/dev/null | grep -m 1 -e decisive -e panic -e rror | cut -c 1-300)"
      fi
    else
      host_limited "clang is unavailable; argv_probe.c, the probe of the start code's argv, is not compiled"
    fi
  else
    echo "   the corpus is not run without references to compare with"
  fi
fi

echo "== 7. mutation proofs"
mkdir -p "$work/mut"
# A mutant counts only once both drivers' sources build; each check answers 1 when the mutation is seen, 0 when not.
mutant_linker() {
  if ! pe_build_driver link_pe "$link_src" "$work/mut"; then
    echo "INVALID MUTANT: link_pe does not build"
    tail -n 5 "$work/mut/link_pe.build"
    return 2
  fi
}
mutant_stub() {
  mutant_linker || return 2
  stub_image "$work/mut/link_pe$EXE" "$work/mut/stub" && return 0
  return 1
}
mutant_hello() {
  mutant_linker || return 2
  image_checks "$work/mut/link_pe$EXE" "$work/obj/hello.obj" "$work/mut/hello" && return 0
  return 1
}
mutate() {
  local label="$1" old="$2" new="$3" checker="$4"
  prove_mutation "$label" "$exe_src" "$old" "$new" -- "$checker" || fail "mutation was not caught: $label"
}
if stub_image "$work/bin/link_pe$EXE" "$work/mut/stub" >/dev/null 2>&1; then
  mutate "a displacement is computed without its relocation's addend" \
    'v = s + a - site' 'v = s - site' mutant_stub
  mutate "an import's thunk reaches one byte short of its slot" \
    'iat_rva(k) - (here + 6_i64)' 'iat_rva(k) - (here + 7_i64)' mutant_stub
  mutate "the entry point is one byte past the entry symbol" \
    'pe_put(image, opt + 16_i64, value_of(winner), 4)' 'pe_put(image, opt + 16_i64, value_of(winner) + 1_i64, 4)' mutant_stub
  mutate "the image is marked for the GUI subsystem" \
    'SUBSYSTEM_CONSOLE  =           3_i64' 'SUBSYSTEM_CONSOLE  =           2_i64' mutant_stub
  mutate "sections are laid out on 1024-byte file blocks" \
    'FILE_ALIGN         =       0x200_i64' 'FILE_ALIGN         =       0x400_i64' mutant_stub
else
  fail "baseline hand-assembled image failed; five mutations were not run"
fi
if [ -n "$start" ] && image_checks "$work/bin/link_pe$EXE" "$work/obj/hello.obj" "$work/mut/hello" >/dev/null 2>&1; then
  mutate "the first stored address of each section gets no base relocation" \
    'if reloc.kind == RelocKind::Abs64 && address?(f)' 'if reloc.kind == RelocKind::Abs64 && address?(f) && r > 0' mutant_hello
  mutate "the function table is written in descending address order" \
    'from = (keys[k.to_i32] & CoffConst::WORD_MASK) * PeConst::PDATA_ENTRY' 'from = (keys[(count - 1_i64 - k).to_i32] & CoffConst::WORD_MASK) * PeConst::PDATA_ENTRY' mutant_hello
  mutate "the TLS directory names the template one byte short" \
    'pe_put(image, at + 8_i64, start + @gsize[PeConst::G_TLS.to_i32], 8)' 'pe_put(image, at + 8_i64, start + @gsize[PeConst::G_TLS.to_i32] - 1_i64, 8)' mutant_hello
elif [ -n "$start" ]; then
  fail "baseline hello image failed; three mutations were not run"
else
  echo "   three mutations of a linked program are not run without the start code's object"
fi

if [ "$failures" -eq 0 ]; then
  echo "== AVAILABLE NATIVE_PE CHECKS PASSED; see host-limited lines for remaining coverage"
  exit 0
fi
echo "== SOME NATIVE_PE CHECKS FAILED"
exit 1

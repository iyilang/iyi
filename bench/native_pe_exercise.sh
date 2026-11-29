#!/usr/bin/env bash
# The native PE linker gate, on each supported host.
#
# The own linker (src/compiler/native/link/pe_exe.iyi) is a function of its input objects, and the hosted compiler
# writes those for x86_64-windows-msvc on any host, so every host links and checks what it can read:
#   - hand-assembled objects (obj_coff stub, probe, comdat) link with no start code into images whose relocated
#     fields are known: the stub's calls reach the thunks of the imports they name, in two DLLs; two objects'
#     thread-locals have section-relative offsets from the one merged template, whose alignment is the larger of
#     theirs; a stored `__ImageBase` is relocated; and eleven pairs of COMDAT sections with one key are kept,
#     replaced or refused as their selection says;
#   - compiler/native/link/link, the compiler's entry, links the same bytes for COFF objects;
#   - each program's object links with the start code's object (rt/start_windows_x86_64.ir, compiled through the
#     LLVM bridge and llc or clang) into an image that passes structural inspection (fixtures/native_pe/check_pe.py),
#     imports exactly the names the linker reported, all of them rows of the linker's table, and links to the same
#     bytes twice;
#   - llvm-readobj reads each image and reports the sections, imports, base relocations and entry point the
#     inspection found;
#   - an import no DLL of the floor exports (`__imp_environ`, fixtures/native_obj/extern_globals) is refused by name.
# On a Windows host it also runs them:
#   - the linker's import table is checked against the export directory of each system DLL it names, forwarders
#     told from implementations, and the Windows build is printed;
#   - each image runs, under a time bound, beside a reference the platform linker (lld-link or link.exe) links from
#     the same object, and the exit status, stdout and stderr must be equal;
#   - two probes are started with command lines of quotes and backslashes: fixtures/native_pe/args_env_probe.iyi
#     reads the line and the environment through kernel32, and fixtures/native_pe/argv_probe.c prints the name and
#     the argv the start code built. On command lines where the start code's rule for the name and the C runtime's
#     part (fixtures/native_pe/command_lines.txt), the start code's rule is what is required.
# Elsewhere those are said to be host-limited. Twenty-three source mutations must each build and then be caught:
# nineteen run on every host, three need the start code's object, and one, of the start code itself, runs only
# where its image does. A patch that changes nothing stops the gate. The objects' own gate is
# bench/native_coff_exercise.sh.

set -uo pipefail

if [ "$#" -ne 0 ]; then
  echo "usage: bash bench/native_pe_exercise.sh" >&2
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
# imports_reported LINK_LOG: the count of imported names link_pe printed for the image it wrote.
imports_reported() {
  tr -d '\r' <"$1" | sed -n 's/^LINKED .* imports \([0-9][0-9]*\) dlls [0-9][0-9]*$/\1/p'
}
# first_error LOG...: the first line that says why a tool stopped.
first_error() {
  cat "$@" 2>/dev/null | tr -d '\r' | grep -m 1 -e panic -e rror | sed 's/^iyi: panic: //' | cut -c 1-300
}

echo "== 1. build the drivers from the source"
if ! pe_build_driver obj_coff "$obj_src" "$work/bin" || ! pe_build_driver link_pe "$link_src" "$work/bin"; then
  echo "   a driver does not build:"
  tail -n 20 "$work/bin/obj_coff.build" "$work/bin/link_pe.build" 2>/dev/null
  echo "== SOME NATIVE_PE CHECKS FAILED"
  exit 1
fi
echo "   obj_coff and link_pe built"

echo "== 2. hand-assembled objects, linked with no start code"
obj="$work/bin/obj_coff$EXE"
# stub_image LINKER DIR: links the hand-assembled program with LINKER and inspects it. Prints the first failure.
stub_image() {
  mkdir -p "$2"
  if ! "$obj" stub "$(native_path "$2/stub.obj")" >"$2/stub.log" 2>&1 ||
     ! "$1" link "$(native_path "$2/stub.exe")" iyi_stub_entry "$(native_path "$2/stub.obj")" >"$2/stub.link" 2>&1; then
    echo "decisive: the hand-assembled object does not link: $(first_error "$2/stub.log" "$2/stub.link")"
    return 1
  fi
  inspect "$(native_path "$2/stub.exe")" --stub --table "$(native_path "$root/$table")" --imports "$(imports_reported "$2/stub.link")"
}
# probe_image LINKER DIR: the program and two probe objects, each with a thread-local, a field that holds its
# section-relative offset, and a stored `__ImageBase`. The second thread-local is the more aligned, so it lands
# 16 bytes into the template and the template takes its alignment.
probe_image() {
  mkdir -p "$2"
  if ! "$obj" stub "$(native_path "$2/stub.obj")" >"$2/objects.log" 2>&1 ||
     ! "$obj" probe "$(native_path "$2/a.obj")" a 8 >>"$2/objects.log" 2>&1 ||
     ! "$obj" probe "$(native_path "$2/b.obj")" b 16 >>"$2/objects.log" 2>&1 ||
     ! "$1" link "$(native_path "$2/probe.exe")" iyi_stub_entry "$(native_path "$2/stub.obj")" "$(native_path "$2/a.obj")" "$(native_path "$2/b.obj")" >"$2/probe.link" 2>&1; then
    echo "decisive: the probe objects do not link: $(first_error "$2/objects.log" "$2/probe.link")"
    return 1
  fi
  inspect "$(native_path "$2/probe.exe")" --stub --expect-tls --table "$(native_path "$root/$table")" --imports "$(imports_reported "$2/probe.link")" \
    --input "$(native_path "$2/stub.obj")" --input "$(native_path "$2/a.obj")" --input "$(native_path "$2/b.obj")" \
    --u32-after iyitls_a=4 --u32-after iyitls_b=20 --u64-after iyibasea=0x140000000 --u64-after iyibaseb=0x140000000
}
# comdat_link LINKER DIR NAME FIRST SECOND: writes two objects that define the key `iyi_comdat_key` in a COMDAT
# section each (FIRST and SECOND are obj_coff comdat's "SELECTION SIZE FILL [FILL2]") and links them behind the
# program. Returns the linker's status, or 2 when the objects could not be written.
comdat_link() {
  # FIRST and SECOND are word lists.
  # shellcheck disable=SC2086
  if ! "$obj" comdat "$(native_path "$2/$3.1.obj")" $4 >"$2/$3.log" 2>&1 || ! "$obj" comdat "$(native_path "$2/$3.2.obj")" $5 >>"$2/$3.log" 2>&1; then
    echo "decisive: COMDAT $3: the fixture objects are not written: $(first_error "$2/$3.log")"
    return 2
  fi
  "$1" link "$(native_path "$2/$3.exe")" iyi_stub_entry "$(native_path "$2/stub.obj")" "$(native_path "$2/$3.1.obj")" "$(native_path "$2/$3.2.obj")" >"$2/$3.link" 2>&1
}
# comdat_refused LINKER DIR NAME FIRST SECOND MESSAGE: the pair must not link, and the refusal says MESSAGE.
comdat_refused() {
  local status=0
  comdat_link "$1" "$2" "$3" "$4" "$5" || status=$?
  [ "$status" -ne 2 ] || return 1
  if [ "$status" -eq 0 ]; then
    echo "decisive: COMDAT $3: the pair linked, and the linker must refuse it: $6"
    return 1
  fi
  if ! grep -qF "$6" "$2/$3.link"; then
    echo "decisive: COMDAT $3: refused without saying '$6': $(first_error "$2/$3.link")"
    return 1
  fi
}
# comdat_kept LINKER DIR NAME FIRST SECOND CHECK...: the pair links, and the image holds and lacks the runs named.
comdat_kept() {
  local linker="$1" dir="$2" name="$3" first="$4" second="$5"
  shift 5
  if ! comdat_link "$linker" "$dir" "$name" "$first" "$second"; then
    echo "decisive: COMDAT $name: the pair does not link: $(first_error "$dir/$name.link")"
    return 1
  fi
  if ! inspect "$(native_path "$dir/$name.exe")" --stub --table "$(native_path "$root/$table")" --imports "$(imports_reported "$dir/$name.link")" "$@" >"$dir/$name.check" 2>&1; then
    echo "decisive: COMDAT $name: $(grep -m 1 '^decisive: ' "$dir/$name.check" | sed 's/^decisive: //')$(grep -m 1 'CHECK NOT RUN' "$dir/$name.check")"
    return 1
  fi
}
# comdat_cases LINKER DIR: one pair per selection the format defines, with different sizes or bytes in the two
# objects: the first object's are 0xa1 (161), the second's 0xb2 (178), and their associated sections' 0xc3 and 0xd4.
comdat_cases() {
  mkdir -p "$2"
  if ! "$obj" stub "$(native_path "$2/stub.obj")" >"$2/stub.log" 2>&1; then
    echo "decisive: the hand-assembled object is not written: $(first_error "$2/stub.log")"
    return 1
  fi
  comdat_refused "$1" "$2" noduplicates "1 16 161" "1 16 161" "and its COMDAT section allows one definition" &&
    comdat_kept "$1" "$2" any "2 16 161" "2 24 178" --holds 161x16 --lacks 178x16 &&
    comdat_kept "$1" "$2" same_size "3 16 161" "3 16 178" --holds 161x16 --lacks 178x16 &&
    comdat_refused "$1" "$2" same_size_differs "3 16 161" "3 24 178" "and its COMDAT section requires one size" &&
    comdat_kept "$1" "$2" exact_match "4 16 161" "4 16 161" --holds 161x16 --lacks 161x32 &&
    comdat_refused "$1" "$2" exact_match_differs "4 16 161" "4 16 162" "and its COMDAT section requires the same" &&
    comdat_kept "$1" "$2" largest_later "6 16 161" "6 24 178" --holds 178x24 --lacks 161x16 &&
    comdat_kept "$1" "$2" largest_first "6 24 178" "6 16 161" --holds 178x24 --lacks 161x16 &&
    comdat_kept "$1" "$2" associative "2 16 161 195" "2 16 178 212" --holds 161x16 --holds 195x8 --lacks 178x16 --lacks 212x8 &&
    comdat_refused "$1" "$2" newest "7 16 161" "7 16 161" "has selection 7, which the linker does not take" &&
    comdat_refused "$1" "$2" mixed "2 16 161" "6 16 161" "selection 2 in object 1 and selection 6 in object 2"
}
if stub_image "$work/bin/link_pe$EXE" "$work/stub" >"$work/stub.check" 2>&1; then
  echo "   $(tail -n 1 "$work/stub.check" | tr -d '\r' | sed "s|$(native_path "$work")/||")"
  echo "   its calls reach the thunks of kernel32's and ucrtbase's imports, each by name, and its lea the message"
  if "$work/bin/link_pe$EXE" dispatch "$(native_path "$work/stub/dispatched.exe")" iyi_stub_entry "$(native_path "$work/stub/stub.obj")" >"$work/stub/dispatch.log" 2>&1 &&
     cmp -s "$work/stub/stub.exe" "$work/stub/dispatched.exe"; then
    echo "   compiler/native/link/link links the same bytes: it takes COFF objects to the PE writer"
  else
    fail "compiler/native/link/link does not link the hand-assembled object to the same image: $(first_error "$work/stub/dispatch.log")"
  fi
else
  fail "the hand-assembled image: $(grep -m 1 -e '^decisive: ' -e 'CHECK NOT RUN' "$work/stub.check" | sed 's/^decisive: //')"
fi
if probe_image "$work/bin/link_pe$EXE" "$work/probe" >"$work/probe.check" 2>&1; then
  echo "   two objects' thread-locals: offsets 4 and 20 from one template aligned to 16, and each stored __ImageBase relocated"
else
  fail "the probe image: $(grep -m 1 -e '^decisive: ' -e 'CHECK NOT RUN' "$work/probe.check" | sed 's/^decisive: //')"
fi
if comdat_cases "$work/bin/link_pe$EXE" "$work/comdat" >"$work/comdat.check" 2>&1; then
  echo "   11 COMDAT pairs: NODUPLICATES refused; ANY, SAME_SIZE and EXACT_MATCH keep the first, and refuse another size or other bytes;"
  echo "     LARGEST keeps the larger in either order; an associated section follows its own; NEWEST and mixed selections refused"
else
  fail "$(grep -m 1 '^decisive: ' "$work/comdat.check" | sed 's/^decisive: //')"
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
    echo "decisive: it does not link: $(first_error "$3.exe.link")"
    return 1
  fi
  inspect "$(native_path "$3.exe")" --expect-tls --summary --table "$(native_path "$root/$table")" --imports "$(imports_reported "$3.exe.link")" \
    --input "$(native_path "$start")" --input "$(native_path "$2")" >"$3.check" 2>&1 || {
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
    tr -d '\r' <"$work/imports.log" | sed 's/^/   /'
    "$PY" "$(native_path "$root/$fixtures/check_imports.py")" "$(native_path "$root/$table")" --where ucrtbase.dll 2>&1 | tr -d '\r' | sed 's/^/   /'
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
name_rule_baseline=0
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
  if [ -f "$work/probe/probe.exe" ]; then
    run_image "$work/probe/probe.exe" "$work/run/probe"
    if [ "$(tr -d '\r' <"$work/run/probe.status")" = 7 ] && cmp -s "$work/run/probe.out" "$root/$fixtures/stub.expected"; then
      echo "   the same program behind a TLS directory of two templates: the loader takes the image, exit 7"
    else
      fail "the probe image: exit $(tr -d '\r' <"$work/run/probe.status"), stdout $(head -c 80 "$work/run/probe.out")"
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
    # The command lines on which the name's two rules part: the prelude's splitter, in both twins, keeps the
    # first argument out of the name.
    if [ -f "$work/exe/args_env_probe.exe" ] && [ -f "$work/reference/args_env_probe.exe" ]; then
      run_image "$work/exe/args_env_probe.exe" "$work/run/args_lines.native" "$root/$fixtures/command_lines.txt"
      run_image "$work/reference/args_env_probe.exe" "$work/run/args_lines.reference" "$root/$fixtures/command_lines.txt"
      if same_run "args_env_probe, on the name's command lines" "$work/run/args_lines.native" "$work/run/args_lines.reference"; then
        grep -qF 'args: ["-x", "y"]' "$work/run/args_lines.native.out" && grep -qF 'args: ["tail more"]' "$work/run/args_lines.native.out" ||
          fail "args_env_probe did not keep the first argument out of the program's name"
      fi
    fi
    if [ -n "$clang_tool" ]; then
      probe="$work/run/argv_probe"
      if pe_c_object "$root/$fixtures/argv_probe.c" "$probe.obj" &&
         link_one "$work/bin/link_pe$EXE" "$probe.obj" "$work/exe/argv_probe.exe" &&
         inspect "$(native_path "$work/exe/argv_probe.exe")" --expect-tls --table "$(native_path "$root/$table")" --imports "$(imports_reported "$work/exe/argv_probe.exe.link")" \
           --input "$(native_path "$start")" --input "$(native_path "$probe.obj")" >"$probe.check" 2>&1 &&
         link_reference "$probe.obj" "$work/reference/argv_probe.exe" msvcrt.lib ucrt.lib vcruntime.lib kernel32.lib; then
        run_image "$work/exe/argv_probe.exe" "$probe.native" "$root/$fixtures/command_tails.txt"
        run_image "$work/reference/argv_probe.exe" "$probe.reference" "$root/$fixtures/command_tails.txt"
        if same_run argv_probe "$probe.native" "$probe.reference"; then
          if grep -qxF '[quoted "inner" text]' <(tr -d '\r' <"$probe.native.out") && grep -q '^status 24$' <(tr -d '\r' <"$probe.native.out") &&
             [ "$(grep -cxF '<argv_probe.exe>' <(tr -d '\r' <"$probe.native.out"))" = "$(grep -c '^== command line' "$probe.native.out")" ]; then
            echo "   argv_probe: the start code's name and argv are the C runtime's for $(grep -c '^== command line' "$probe.native.out") command lines, and __chkstk, _fltused, the TLS block and a weak function worked"
          else
            fail "argv_probe ran equal to its reference but did not print the expected name, argument or status"
          fi
        fi
        # Where the two rules for the name part, the start code's is the prelude's, and that is what is required.
        run_image "$work/exe/argv_probe.exe" "$work/run/name_rule.native" "$root/$fixtures/command_lines.txt"
        run_image "$work/reference/argv_probe.exe" "$work/run/name_rule.reference" "$root/$fixtures/command_lines.txt"
        if cmp -s "$work/run/name_rule.native.out" "$root/$fixtures/command_lines.expected"; then
          if cmp -s "$work/run/name_rule.native.out" "$work/run/name_rule.reference.out"; then
            echo "   argv_probe: a name ends at its closing quote for $(grep -c '^== command line' "$work/run/name_rule.native.out") command lines, as the prelude splits them; this host's C runtime splits them alike"
          else
            echo "   argv_probe: a name ends at its closing quote for $(grep -c '^== command line' "$work/run/name_rule.native.out") command lines, as the prelude splits them; this host's C runtime runs the name on, which is the rule the start code does not take"
          fi
          name_rule_baseline=1
        else
          fail "argv_probe: the start code does not end the name at its closing quote: $(diff "$root/$fixtures/command_lines.expected" "$work/run/name_rule.native.out" | grep -m 2 '^[<>]' | tr -d '\r' | tr '\n' ' ' | cut -c 1-200)"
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
# A mutant counts only once the linker's driver builds; each check answers 1 when the mutation is seen, 0 when not.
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
mutant_probe() {
  mutant_linker || return 2
  probe_image "$work/mut/link_pe$EXE" "$work/mut/probe" && return 0
  return 1
}
mutant_comdat() {
  mutant_linker || return 2
  comdat_cases "$work/mut/link_pe$EXE" "$work/mut/comdat" && return 0
  return 1
}
mutant_hello() {
  mutant_linker || return 2
  image_checks "$work/mut/link_pe$EXE" "$work/obj/hello.obj" "$work/mut/hello" && return 0
  return 1
}
# The start code's mutant is compiled and linked with the linker as it is, and judged by what the probe prints.
mutant_start() {
  rm -f "$work/mut/start.obj"
  if ! (pe_start_object "$work/mut/start.obj") >"$work/mut/start.log" 2>&1 ||
     ! "$work/bin/link_pe$EXE" link "$(native_path "$work/mut/argv_probe.exe")" "$entry" "$(native_path "$work/mut/start.obj")" "$(native_path "$work/run/argv_probe.obj")" >"$work/mut/argv_probe.link" 2>&1; then
    echo "INVALID MUTANT: the start code does not compile and link"
    tail -n 5 "$work/mut/start.log" "$work/mut/argv_probe.link"
    return 2
  fi
  run_image "$work/mut/argv_probe.exe" "$work/mut/name_rule" "$root/$fixtures/command_lines.txt"
  if cmp -s "$work/mut/name_rule.out" "$root/$fixtures/command_lines.expected"; then
    return 0
  fi
  echo "decisive: the probe prints $(diff "$root/$fixtures/command_lines.expected" "$work/mut/name_rule.out" | grep -m 2 '^[<>]' | tr -d '\r' | tr '\n' ' ' | cut -c 1-200)"
  return 1
}
mutate() {
  local label="$1" old="$2" new="$3" checker="$4"
  prove_mutation "$label" "${5:-$exe_src}" "$old" "$new" -- "$checker" || fail "mutation was not caught: $label"
}
if stub_image "$work/bin/link_pe$EXE" "$work/mut/stub" >/dev/null 2>&1; then
  mutate "a displacement is computed without its relocation's addend" \
    'v = s + a - site' 'v = s - site' mutant_stub
  mutate "an import's thunk reaches one byte short of its slot" \
    'iat_rva(k) - (here + 6_i64)' 'iat_rva(k) - (here + 7_i64)' mutant_stub
  mutate "an imported name is bound to the name before it in its DLL's list" \
    'use_import(f, @floor_key[name], PeConst::R_THUNK)' 'use_import(f, @floor_key[name] - 1_i64, PeConst::R_THUNK)' mutant_stub
  mutate "the import directory is written to the resource directory's entry" \
    'DIR_IMPORT         =           1_i64' 'DIR_IMPORT         =           2_i64' mutant_stub
  mutate "the entry point is one byte past the entry symbol" \
    'pe_put(image, opt + 16_i64, value_of(winner), 4)' 'pe_put(image, opt + 16_i64, value_of(winner) + 1_i64, 4)' mutant_stub
  mutate "the image is marked for the GUI subsystem" \
    'SUBSYSTEM_CONSOLE  =           3_i64' 'SUBSYSTEM_CONSOLE  =           2_i64' mutant_stub
  mutate "the image states subsystem version 1.0" \
    'pe_put(image, opt + 48_i64, 6_i64, 2)' 'pe_put(image, opt + 48_i64, 1_i64, 2)' mutant_stub
  mutate "the image states no initialized data" \
    'pe_put(image, opt + 8_i64, initialized, 4)' 'pe_put(image, opt + 8_i64, 0_i64, 4)' mutant_stub
  mutate "sections are laid out on 1024-byte file blocks" \
    'FILE_ALIGN         =       0x200_i64' 'FILE_ALIGN         =       0x400_i64' mutant_stub
else
  fail "baseline hand-assembled image failed; nine mutations were not run"
fi
if probe_image "$work/bin/link_pe$EXE" "$work/mut/probe" >/dev/null 2>&1; then
  mutate "a section-relative offset is taken from the object's own section, not the merged one" \
    'pe_put(image, at, s + a - @out_addr[osec.to_i32], 4)' 'pe_put(image, at, s + a - (site - reloc.offset), 4)' mutant_probe
  mutate "the TLS directory states an alignment of one byte" \
    'pe_put(image, at + 36_i64, n.unsafe_shl(CoffConst::SCN_ALIGN_SHIFT), 4)' 'pe_put(image, at + 36_i64, 1_i64.unsafe_shl(CoffConst::SCN_ALIGN_SHIFT), 4)' mutant_probe
  mutate "a stored image base gets no base relocation" \
    'if reloc.kind == RelocKind::Abs64 && address?(f)' 'if reloc.kind == RelocKind::Abs64 && address?(f) && @rk[f.to_i32] != PeConst::R_BASE' mutant_probe
else
  fail "baseline probe image failed; three mutations were not run"
fi
if comdat_cases "$work/bin/link_pe$EXE" "$work/mut/comdat" >/dev/null 2>&1; then
  mutate "COMDAT NODUPLICATES: a second definition is dropped without a word" \
    'elsif choice == PeConst::COMDAT_NODUPLICATE' 'elsif choice == 99_i64' mutant_comdat
  mutate "COMDAT ANY: the later definition replaces the first" \
    'elsif choice == PeConst::COMDAT_LARGEST && sec.size > first.size' 'elsif choice == PeConst::COMDAT_ANY || (choice == PeConst::COMDAT_LARGEST && sec.size > first.size)' mutant_comdat
  mutate "COMDAT SAME_SIZE: another size is dropped without a word" \
    'elsif choice == PeConst::COMDAT_SAME_SIZE && sec.size != first.size' 'elsif choice == PeConst::COMDAT_SAME_SIZE && sec.size > 4096_i64' mutant_comdat
  mutate "COMDAT EXACT_MATCH: only the sizes are compared" \
    'elsif choice == PeConst::COMDAT_EXACT_MATCH && !same_bytes?(sec, first)' 'elsif choice == PeConst::COMDAT_EXACT_MATCH && sec.size != first.size' mutant_comdat
  mutate "COMDAT LARGEST: the smaller definition is kept" \
    'elsif choice == PeConst::COMDAT_LARGEST && sec.size > first.size' 'elsif choice == PeConst::COMDAT_LARGEST && sec.size < first.size' mutant_comdat
  mutate "COMDAT ASSOCIATIVE: a section associated to a dropped one is kept" \
    'if @sec_group[@sec_assoc[flat].to_i32] < 0_i64' 'if @sec_group[@sec_assoc[flat].to_i32] < -1_i64' mutant_comdat
  mutate "COMDAT NEWEST: taken as if it were ANY" \
    'if choice < PeConst::COMDAT_NODUPLICATE || choice > PeConst::COMDAT_LARGEST' 'if choice < PeConst::COMDAT_NODUPLICATE || choice > 7_i64' mutant_comdat
else
  fail "baseline COMDAT pairs failed; seven mutations were not run"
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
if [ "$name_rule_baseline" = 1 ]; then
  mutate "the program's name runs on past its closing quote, as the rule that switches quoting had it" \
    'br i1 %q3, label %name_close, label %name_quoted_copy' 'br i1 %q3, label %name_bare, label %name_quoted_copy' mutant_start "$PE_START_IR"
else
  echo "   the start code's name rule is mutated only where its image runs and argv_probe.c compiles"
fi

if [ "$failures" -eq 0 ]; then
  echo "== AVAILABLE NATIVE_PE CHECKS PASSED; see host-limited lines for remaining coverage"
  exit 0
fi
echo "== SOME NATIVE_PE CHECKS FAILED"
exit 1

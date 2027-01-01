#!/usr/bin/env bash
# A program that names a C library of its own is linked with it by the iyi-written compiler as by the hosted one.
#
#     bash bench/selfhost_link_libraries_exercise.sh
#
# The iyi-written compiler links most programs itself, with no tool of the system (native/link/ask.iyi). A program that
# names a library, a framework or linker flags of its own, or calls a system function its own linkers do not know, is
# linked by the system's linker: `cc` on Linux and macOS (native/link/libc_link.iyi), Microsoft's link.exe on Windows
# (native/link/msvc_link.iyi). This gate builds a small C library (fixtures/link_libraries/zork.c) in a directory
# whose name has a space, shared and static, and proves on the system it runs on:
#   1. Every form of `@[Link]` builds and prints what the hosted compiler's build prints: a library by its name, with
#      `dll:`, `pkg_config:`, `static:` and `ldflags:`, `--link-flags`, two static libraries that need an order and the C
#      runtime, a library's variable, a thread-local one, a callback, a system function, a framework, with `--release`,
#      through `iyi run` and `iyi test`, and through an artifact; a panic's frames have the same files and lines.
#   2. What cannot be linked is refused by a sentence that names it: a missing library, a missing linker, a command in
#      `ldflags:`, a package's name that is an option, a build for another system. `--cross-compile` prints the command.
#   3. A program with no library of its own needs no linker: it builds where CC names none.
#   4. Broken copies of the compiler are caught by these programs.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
. "$REPO/bench/floor_base.sh" || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-link-libraries.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
cd "$REPO" || exit 1

IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
FX="$REPO_NATIVE/bench/fixtures/link_libraries"
LIBS="$WORK/own libraries"
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
unset CC LIB IYI_LIBRARY_PATH PKG_CONFIG_PATH
mkdir -p "$LIBS" "$WORK/out" "$WORK/packages" "$WORK/tools"
status=0

fail() {
  echo "  FAIL: $1"
  status=1
}

case "$HOST_ID" in
  linux-x86_64) OTHER=aarch64-apple-darwin ;;
  darwin-arm64) OTHER=x86_64-pc-windows-msvc ;;
  windows-x86_64) OTHER=x86_64-unknown-linux-gnu ;;
  *)
    host_limited "the iyi-written compiler builds no program on $HOST_ID"
    exit 0 ;;
esac

# ── the C library
c_compile() { # c_compile <define> <object>
  if [ "$HOST_OS" = windows ]; then
    MSYS_NO_PATHCONV=1 "$MSVC/cl.exe" /nologo /c /Zl /GS- "/D$1" "/Fo$(native_path "$2")" "$(native_path "$REPO/bench/fixtures/link_libraries/zork.c")"
  else
    cc -c -fPIC "-D$1" -o "$2" "$REPO/bench/fixtures/link_libraries/zork.c"
  fi
}

build_libraries() {
  if [ "$HOST_OS" = windows ]; then
    local dumpbin
    dumpbin="$(find_dumpbin)" || return 1
    [ "$dumpbin" != dumpbin ] || dumpbin="$(command -v dumpbin)"
    MSVC="$(dirname "$dumpbin")"
    c_compile ZORK_SHARED "$WORK/zork.obj" && c_compile ZORK_NEEDS "$WORK/needs.obj" && c_compile ZORK_BASE "$WORK/base.obj" || return 1
    (cd "$LIBS" && export MSYS_NO_PATHCONV=1 &&
      "$MSVC/link.exe" /nologo /DLL /NOENTRY /NODEFAULTLIB /OUT:zork.dll "$WORK_NATIVE/zork.obj" &&
      "$MSVC/lib.exe" /nologo /OUT:zorkneeds.lib "$WORK_NATIVE/needs.obj" &&
      "$MSVC/lib.exe" /nologo /OUT:zorkbase.lib "$WORK_NATIVE/base.obj")
    return
  fi
  c_compile ZORK_SHARED "$WORK/zork.o" && c_compile ZORK_NEEDS "$WORK/needs.o" && c_compile ZORK_BASE "$WORK/base.o" &&
    c_compile ZORK_THREAD "$WORK/thread.o" || return 1
  if [ "$HOST_OS" = darwin ]; then
    cc -dynamiclib -install_name "$LIBS/libzork.dylib" -o "$LIBS/libzork.dylib" "$WORK/zork.o" &&
      cc -dynamiclib -install_name "$LIBS/libzorkthread.dylib" -o "$LIBS/libzorkthread.dylib" "$WORK/thread.o"
  else
    cc -shared -o "$LIBS/libzork.so" "$WORK/zork.o" && cc -shared -o "$LIBS/libzorkthread.so" "$WORK/thread.o"
  fi || return 1
  ar rcs "$LIBS/libzorkneeds.a" "$WORK/needs.o" && ar rcs "$LIBS/libzorkbase.a" "$WORK/base.o"
}

echo "== 1. The C library and stage one"
if ! build_libraries >"$WORK/libraries.log" 2>&1; then
  cat "$WORK/libraries.log"
  echo "FAIL: the C library does not build"
  exit 1
fi
LIBS_NATIVE="$(native_path "$LIBS")" || exit 1
if [ "$HOST_OS" = linux ]; then export LD_LIBRARY_PATH="$LIBS"; fi
# A pkg-config of the gate's own, which knows one package and says what it was asked: not every host has one. It answers
# in the words of a shell, as pkg-config does.
if [ "$HOST_OS" != windows ]; then
  cat >"$WORK/tools/pkg-config" <<SHIM
#!/bin/sh
echo "\$*" >>"$WORK/asked"
case "\$*" in
  *zork-package|*zork-found) echo "'-L$LIBS' -lzork"; exit 0 ;;
  zork-package|zork-found|--version) exit 0 ;;
esac
exit 1
SHIM
  chmod +x "$WORK/tools/pkg-config"
fi

build_stage1() { # build_stage1 <output>
  "$IYI" build -o "$(native_path "$1")" "$REPO_NATIVE/src/compiler/stage1.iyi" >"$WORK/stage1.log" 2>&1
}
STAGE1="$WORK/stage1$EXE"
if ! build_stage1 "$STAGE1"; then
  cat "$WORK/stage1.log"
  echo "FAIL: stage one did not build"
  exit 1
fi

# ── the programs
WITH_LIBS="IYI_LIBRARY_PATH=$LIBS_NATIVE"
# build_with COMPILER NAME OUT [ENV...] -- [ARGUMENTS...]: RC and OUT.log
build_with() {
  local compiler="$1" name="$2" out="$3"
  local -a env_words=()
  [ "$name" = dll ] || rm -f "$WORK/out/zork.dll" # the one a broken copy left
  shift 3
  while [ "$1" != -- ]; do env_words+=("$1"); shift; done
  shift
  [ -n "${KEEP:-}" ] || rm -rf "$WORK/out/$out"*
  RC=0
  env PATH="$WORK/tools:$PATH" ${env_words[@]+"${env_words[@]}"} "$compiler" build --no-color -o "$WORK_NATIVE/out/$out$EXE" "$@" "$FX/$name.iyi" >"$WORK/out/$out.log" 2>&1 || RC=$?
  tr -d '\r' <"$WORK/out/$out.log" >"$WORK/out/$out.txt"
}

# What a built program prints and how it ends, without what no two builds share: the address of a frame, the build's
# directory, and the C runtime's own frames.
run_of() { # run_of OUT
  local rc=0
  # Windows looks for a program's DLLs beside it and on the path.
  (cd "$WORK" && PATH="$LIBS:$PATH" "$WORK/out/$1$EXE") >"$WORK/out/$1.run" 2>&1 || rc=$?
  tr -d '\r' <"$WORK/out/$1.run" | sed -e 's/ \[0x[0-9a-f]*\]$/ [address]/' -e "s/^\([0-9]*  *\)$1 /\1program /" | grep -v '^[0-9]*  *\[0x' >"$WORK/out/$1.said"
  echo "status $rc" >>"$WORK/out/$1.said"
}

# same LABEL NAME [ENV...] -- [ARGUMENTS...]: 0 when both compilers build it and the programs say the same.
same() {
  local label="$1" name="$2"
  shift 2
  build_with "$IYI" "$name" hosted "$@"
  if [ "$RC" -ne 0 ]; then
    cat "$WORK/out/hosted.log" >&2
    echo "  INVALID: $label: the hosted compiler does not build it" >&2
    return 2
  fi
  run_of hosted
  if [ "$(wc -l <"$WORK/out/hosted.said")" -lt 2 ]; then
    cat "$WORK/out/hosted.said" >&2
    echo "  INVALID: $label: the hosted compiler's program says nothing" >&2
    return 2
  fi
  build_with "$STAGE1" "$name" own "$@"
  if [ "$RC" -ne 0 ]; then
    echo "decisive: $label: not built: $(grep -m 1 . "$WORK/out/own.txt")"
    return 1
  fi
  run_of own
  # `__iyi_index_fail` ends in its call of `raise`, so the return address of hosted's program, which LLVM lays out with
  # nothing after that call, is the next function's first byte and is named for it: frame 0 is held to its file and line.
  if [ "$name" = lines ]; then
    for who in hosted own; do
      sed -E 's/^(0 +).* at /\1at /' "$WORK/out/$who.said" >"$WORK/out/$who.held" && mv "$WORK/out/$who.held" "$WORK/out/$who.said"
    done
  fi
  if ! cmp -s "$WORK/out/hosted.said" "$WORK/out/own.said"; then
    echo "decisive: $label: the program says something else than hosted's"
    diff "$WORK/out/hosted.said" "$WORK/out/own.said"
    return 1
  fi
}

# refused LABEL NAME TEXT [ENV...] -- [ARGUMENTS...]: 0 when stage one refuses it with a sentence that holds TEXT.
refused() {
  local label="$1" name="$2" text="$3"
  shift 3
  build_with "$STAGE1" "$name" own "$@"
  if [ "$RC" -eq 1 ] && [ ! -e "$WORK/out/own$EXE" ] && grep -Fq -- "$text" "$WORK/out/own.txt"; then return 0; fi
  echo "decisive: $label: ended with $RC and not with '$text': $(grep -m 1 . "$WORK/out/own.txt")"
  return 1
}

# ── the cases: each answers 0 as expected, 1 decisive (printed), 2 invalid
LIBRARY="-lnosuchzork" NAME=nosuchzork
LINK_HERE="-L$LIBS_NATIVE"
if [ "$HOST_OS" = windows ]; then
  LIBRARY="nosuchzork.lib" NAME=nosuchzork.lib LINK_HERE="/LIBPATH:$LIBS_NATIVE"
fi

case_named() { same "a library by its name" named "$WITH_LIBS" --; }
case_release() { same "a library by its name, --release" named "$WITH_LIBS" -- --release; }
case_data() { same "a library's variable" data "$WITH_LIBS" --; }
case_order() { same "two static libraries in their order" order "$WITH_LIBS" --; }
case_flags() { same "a library in ldflags" flags "$WITH_LIBS" --; }
case_system() { same "a system function the own linker does not know" system --; }
case_lines() { same "the lines of a panic's frames" lines "$WITH_LIBS" --; }
# Each compiler builds over what the other one left under the same name, and the program that comes out is its own, with
# its lines: a person who updates from 0.22.0 has the hosted compiler's programs and caches.
case_over() {
  local name who compiler
  for name in over lines; do
    for who in hosted own; do
      compiler="$IYI"
      [ "$who" = hosted ] || compiler="$STAGE1"
      build_with "$compiler" "$name" "$who" "$WITH_LIBS" --
      run_of "$who"
      if [ "$RC" -ne 0 ] || ! grep -q "$name.iyi:[0-9]" "$WORK/out/$who.said"; then
        cat "$WORK/out/$who.txt" "$WORK/out/$who.said"
        echo "decisive: $name: the $who build has no lines"
        return 1
      fi
    done
    rm -rf "$WORK/out/both"*
    for who in own hosted own; do
      compiler="$IYI"
      [ "$who" = hosted ] || compiler="$STAGE1"
      KEEP=1 build_with "$compiler" "$name" both "$WITH_LIBS" --
      if [ "$RC" -ne 0 ]; then
        echo "decisive: $name: $who over the other compiler's files: not built: $(grep -m 1 . "$WORK/out/both.txt")"
        return 1
      fi
      run_of both
      if ! cmp -s "$WORK/out/$who.said" "$WORK/out/both.said"; then
        echo "decisive: $name: $who over the other compiler's files says something else than alone"
        diff "$WORK/out/$who.said" "$WORK/out/both.said"
        return 1
      fi
    done
  done
}
case_package() { same "a library as a package" package "$([ "$HOST_OS" = windows ] && echo "$WITH_LIBS" || echo A=)" --; }
case_framework() {
  [ "$HOST_OS" = darwin ] || return 0
  same "another framework" framework --
}
case_thread_local() {
  [ "$HOST_OS" != windows ] || return 0 # Windows shares no thread-local between a DLL and a program
  same "a library's thread-local variable" thread_local "$WITH_LIBS" --
}
case_library_package() {
  [ "$HOST_OS" != windows ] || return 0
  # A library with no `pkg_config:` is asked about by its own name.
  sed 's/"zork"/"zork-found"/' "$REPO/bench/fixtures/link_libraries/named.iyi" >"$WORK/found.iyi"
  local FX="$WORK_NATIVE"
  same "a library pkg-config knows by its name" found --
}
case_link_flags() {
  local library=-lzork
  [ "$HOST_OS" != windows ] || library=zork.lib
  same "a library in --link-flags" bare -- --link-flags "\"$LINK_HERE\" $library"
}
case_dll() {
  same "a library with its DLL" dll "$WITH_LIBS" -- || return
  if [ "$HOST_OS" = windows ]; then
    if ! cmp -s "$LIBS/zork.dll" "$WORK/out/zork.dll"; then
      echo "decisive: zork.dll is not beside the program"
      return 1
    fi
    # Another DLL of the name is replaced, and the program never ran on the one `PATH` might have.
    printf 'another' >"$WORK/out/zork.dll"
    build_with "$STAGE1" dll own "$WITH_LIBS" --
    if ! cmp -s "$LIBS/zork.dll" "$WORK/out/zork.dll"; then
      echo "decisive: another zork.dll beside the program was kept"
      return 1
    fi
    rm -f "$WORK/out/zork.dll"
  elif [ -e "$WORK/out/zork.dll" ]; then
    echo "decisive: a DLL was placed beside a program that is not Windows'"
    return 1
  fi
}
case_run_and_test() {
  local rc=0 said
  said="$(env "$WITH_LIBS" "$STAGE1" run "$FX/dll.iyi" 2>&1 | tr -d '\r')" || rc=$?
  if [ "$said" != 42 ]; then
    echo "decisive: iyi run of a program with a DLL says: $said"
    return 1
  fi
  env "$WITH_LIBS" "$STAGE1" test "$FX/zork_test.iyi" >"$WORK/out/test.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "decisive: iyi test of a program with a DLL ended with $rc"
    cat "$WORK/out/test.log"
    return 1
  fi
}
case_artifact() {
  local compiler out rc
  # Alone, for a module whose source is beside the program is compiled from it.
  mkdir -p "$WORK/out/alone" && cp "$FX/through_artifact.iyi" "$WORK/out/alone" || return 2
  for compiler in "$IYI" "$STAGE1"; do
    out="$WORK/out/artifacts"
    rm -rf "$out" "$WORK/out/through$EXE"
    rc=0
    env "$WITH_LIBS" "$compiler" build -o "$WORK_NATIVE/out/whole$EXE" --emit-iyimod "$(native_path "$out")" "$FX/through_artifact.iyi" >"$WORK/out/artifact.log" 2>&1 &&
      env "$WITH_LIBS" "$compiler" build -o "$WORK_NATIVE/out/through$EXE" --use-iyimod "$(native_path "$out")" "$WORK_NATIVE/out/alone/through_artifact.iyi" >>"$WORK/out/artifact.log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ] || [ "$("$WORK/out/through$EXE" 2>&1 | tr -d '\r')" != 42 ]; then
      cat "$WORK/out/artifact.log"
      [ "$compiler" = "$STAGE1" ] || return 2
      echo "decisive: a library of a module read from its artifact is not linked"
      return 1
    fi
  done
  rm -f "$WORK/out/zork.dll"
}

case_missing() { refused "a library that is nowhere" missing "the program links with $LIBRARY, and" "$WITH_LIBS" -- && grep -Fq "$NAME" "$WORK/out/own.txt" && grep -Fq "put its directory in IYI_LIBRARY_PATH" "$WORK/out/own.txt"; }
case_no_linker() { refused "no linker" named "so the C compiler no-such-linker links it, which could not be started" "$WITH_LIBS" CC=no-such-linker --; }
[ "$HOST_OS" != windows ] || case_no_linker() { refused "no linker" named "so no-such-linker links it, which could not be started: install the Visual Studio Build Tools" "$WITH_LIBS" CC=no-such-linker --; }
case_command() {
  refused "a command in ldflags" command "is refused" "$WITH_LIBS" -- || return
  grep -Fq 'pkg_config: "NAME"' "$WORK/out/own.txt" && return
  echo "decisive: the refusal of a command in ldflags does not name what does its work: $(cat "$WORK/out/own.txt")"
  return 1
}
case_package_name() {
  [ "$HOST_OS" != windows ] || return 0
  : >"$WORK/asked"
  refused "an option as a package's name" package_name "is not a package's name" -- || return 1
  if [ -s "$WORK/asked" ]; then echo "decisive: pkg-config was started for an option: $(cat "$WORK/asked")"; return 1; fi
}
case_other_system() { refused "a build for another system" named "only a linker of $OTHER links that: --cross-compile" "$WITH_LIBS" -- --target "$OTHER"; }
case_cross_command() {
  local library=-lzork
  [ "$HOST_OS" != windows ] || library=zork.lib
  build_with "$STAGE1" named own "$WITH_LIBS" -- --cross-compile
  [ "$RC" -eq 0 ] && grep -Fq "own libraries" "$WORK/out/own.txt" && grep -Fq -- "$library" "$WORK/out/own.txt" && return 0
  echo "decisive: --cross-compile printed no command with the library: $(cat "$WORK/out/own.txt")"
  return 1
}
# `--verbose` prints the command of the linker it runs, as hosted does: the objects by name, kept in the cache
# directory's folder of the program, and the program where it ends up. A script runs it again from there (another C
# runtime, say: kriterm's release build), and the same program comes out.
case_verbose() {
  local line folder
  rm -rf "$WORK"/cache/*-named.iyi # objects an earlier compiler kept
  build_with "$STAGE1" named own "$WITH_LIBS" -- --verbose
  line="$(grep -E '^cc |link\.exe"? ' "$WORK/out/own.txt" | tail -n 1)"
  folder="$(ls -d "$WORK"/cache/*-named.iyi 2>/dev/null | head -n 1)"
  if [ "$RC" -ne 0 ] || [ -z "$line" ] || [ -z "$folder" ]; then
    echo "decisive: build --verbose printed no linker command, or kept no objects: $(cat "$WORK/out/own.txt")"
    return 1
  fi
  run_of own
  cp "$WORK/out/own.said" "$WORK/out/verbose.said"
  rm -f "$WORK/out/own$EXE"
  if [ "$HOST_OS" = windows ]; then
    printf '%s\r\n' "${line//%/%%}" >"$folder/again.bat"
    (cd "$folder" && MSYS_NO_PATHCONV=1 cmd /c again.bat) >"$WORK/out/again.log" 2>&1
  else
    (cd "$folder" && eval "$line") >"$WORK/out/again.log" 2>&1
  fi
  if [ ! -x "$WORK/out/own$EXE" ]; then
    echo "decisive: the printed command does not link from the objects' folder: $line"
    cat "$WORK/out/again.log"
    return 1
  fi
  run_of own
  cmp -s "$WORK/out/own.said" "$WORK/out/verbose.said" && return 0
  echo "decisive: the printed command links another program"
  diff "$WORK/out/verbose.said" "$WORK/out/own.said"
  return 1
}
case_no_library() {
  local rc=0
  env CC=no-such-linker "$STAGE1" build -o "$WORK_NATIVE/out/plain$EXE" "$REPO_NATIVE/samples/iyi/hello.iyi" >"$WORK/out/plain.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && [ -x "$WORK/out/plain$EXE" ] && return 0
  echo "decisive: a program with no library of its own asked for a linker: $(cat "$WORK/out/plain.log")"
  return 1
}

CASES="named release data order flags system lines over package framework thread_local library_package link_flags dll run_and_test artifact missing no_linker command package_name other_system cross_command no_library verbose"

# cases [NAME...]: runs them; 2 when one is invalid, else 1 when one is decisive.
cases() {
  local name rc worst=0
  for name in "$@"; do
    rc=0
    "case_$name" || rc=$?
    if [ "$rc" -eq 0 ]; then
      [ -n "${QUIET:-}" ] || echo "  ok: $name"
    elif [ "$rc" -eq 2 ] || [ "$worst" -eq 2 ]; then
      worst=2
    else
      worst=1
    fi
  done
  return "$worst"
}

echo "== 2. The programs, held to the hosted compiler's"
# shellcheck disable=SC2086
if ! cases $CASES; then fail "a program with a C library of its own"; fi

echo "== 3. Broken copies"
if [ "$status" -ne 0 ]; then
  echo "  NOT PROVEN: the programs above fail"
  echo "FAIL: selfhost_link_libraries_exercise"
  exit 1
fi
mutant() { # mutant CASE...: the cases with a broken compiler
  STAGE1="$WORK/mutant$EXE"
  rm -f "$STAGE1"
  if ! build_stage1 "$STAGE1"; then
    echo "  mutant did not compile; it cannot count as caught"
    tail -n 20 "$WORK/stage1.log"
    return 2
  fi
  QUIET=1 cases "$@"
}
LOWER="$REPO/src/compiler/lower/program.iyi"
LINK="$REPO/src/compiler/native/link"
prove() { prove_mutation "$@" || status=1; }

prove "--verbose prints no linker command" "$LINK/ask.iyi" \
  '    STDOUT.puts line.join(" ")' '    line.join(" ")' -- mutant verbose
prove "the objects of the printed command are not kept" "$LINK/ask.iyi" \
  '        File.write?(File.join(directory, name), File.read(word))' '        nil' -- mutant verbose
prove "the printed command writes the link's temporary file" "$LINK/ask.iyi" \
  '        word = word.sub(built, output)' '        nil' -- mutant verbose

if [ "$HOST_OS" = windows ]; then
  prove "Microsoft's linker does not look where IYI_LIBRARY_PATH says" "$LINK/msvc_link.iyi" \
    '  searched = tools.library_paths + ask.library_paths + given + lib_paths' '  searched = tools.library_paths + given + lib_paths' -- mutant named
  prove "a library's variable is read as the program's own" "$REPO/src/compiler/lower/call.iyi" \
    '  made.dll_import = low.module.target.windows?' '  made.dll_import = false && low.module.target.windows?' -- mutant data
  prove "the DLL is not placed beside the program" "$LOWER" \
    '  place_dlls(annotations.compact_map' '  place_dlls(annotations.select { |ann| false }.compact_map' -- mutant dll
  prove "a DLL of the name is kept whatever it is" "$LINK/dlls.iyi" \
    '    return if there.same_file?(info) || (there.size' '    return if true || (there.size' -- mutant dll
  prove "the C runtime's import libraries, which the prelude names, need Microsoft's linker" "$LINK/msvc_link.iyi" \
    '  return true if lower == "msvcrt.lib" || lower == "ucrt.lib" || lower == "vcruntime.lib" # msvc-crt-library' '  nil' -- mutant no_library
  prove "the database's table of streams is full" "$REPO/src/compiler/native/obj/pdb.iyi" \
    '  w.put_le(4_i64, 4) # capacity' '  w.put_le(1_i64, 4) # capacity' -- mutant over
  prove "the database's file names are not counted" "$REPO/src/compiler/native/obj/pdb.iyi" \
    '  w.put_le(files.size.to_i64, 4)' '  nil' -- mutant over
  prove "the object says nothing of lines" "$LINK/msvc_link.iyi" \
    '    add_codeview(obj) if ask.debug' '    nil' -- mutant lines
else
  prove "cc does not look where IYI_LIBRARY_PATH says" "$LINK/libc_link.iyi" \
    '  ask.library_paths.each { |path| args << "-L#{path}" if Dir.exists?(path) } # library-path-searched' '  nil' -- mutant named
  prove "pkg-config is not asked about a library's own name" "$LOWER" \
    '      found = package_flags(library, static_link) if found.nil? && host # library-asked-as-package' '      nil' -- mutant library_package
  prove "a package's name is handed over whatever it is" "$LINK/pkg_config.iyi" \
    '  return false if name.empty? || name.starts_with?("-")' '  return true if name.starts_with?("-")' -- mutant package_name
fi
if [ "$HOST_OS" = linux ]; then
  prove "the libs' annotations go first to last on the link line" "$LOWER" \
    $'  i = annotations.size - 1\n  while i >= 0\n    ann = annotations[i]\n    i -= 1' $'  i = 0\n  while i < annotations.size\n    ann = annotations[i]\n    i += 1' -- mutant order
  prove "a library's thread-local is read at the thread pointer" "$REPO/src/compiler/native/amd64/isel.iyi" \
    '      address = tied(XOp::Add, thread_pointer, offset)' '      address = thread_pointer' -- mutant thread_local
else
  prove "a name the own linker does not know is refused, not handed on" "$REPO/src/compiler/native/driver.iyi" \
    '    name = foreign_name(mod, objects, ask)' '    name = nil' -- mutant system
fi
if [ "$HOST_OS" = darwin ]; then
  prove "the lines are not written beside the program" "$LINK/libc_link.iyi" \
    '      companions[".dwarf"] = lines' '      nil' -- mutant lines
  prove "a framework is left off the link line" "$LOWER" \
    '      ask.add(["-framework", framework], own, "the framework #{framework}") # framework-linked' '      nil' -- mutant framework
fi

if [ "$status" -eq 0 ]; then
  echo "PASS: selfhost_link_libraries_exercise"
else
  echo "FAIL: selfhost_link_libraries_exercise"
fi
exit "$status"

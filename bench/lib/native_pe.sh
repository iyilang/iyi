#!/usr/bin/env bash
# Shared by the native COFF object gate (bench/native_coff_exercise.sh) and the native PE linker gate
# (bench/native_pe_exercise.sh): the LLVM tools either may use, the Windows object corpus, and the start code's object.
#
#   . "$root/bench/lib/host.sh"; . "$root/bench/lib/native_pe.sh"
#
# The caller has set root, work, PY and HOSTED_COMPILER, and defines fail().

PE_TARGET=x86_64-windows-msvc
PE_START_IR=src/compiler/native/rt/start_windows_x86_64.ir

pe_shell_path() {
  case "$1" in
    [A-Za-z]:[\\/]*) if [ "$HOST_OS" = windows ]; then cygpath -u "$1"; else printf '%s\n' "$1"; fi ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# pe_resolve_tool REQUESTED NAME: the tool an environment variable names, else NAME beside the LLVM the hosted
# bridge uses, in LLVM_PATH, in Program Files, or on PATH. Prints nothing and fails when there is none.
pe_resolve_tool() {
  local requested="$1" name="$2" candidate found="" dir
  if [ -n "$requested" ]; then
    candidate="$(pe_shell_path "$requested")"
    found="$(command -v "$candidate" 2>/dev/null || true)"
  else
    for dir in "$pe_llvm_bindir" "${LLVM_PATH:-}/bin" "${ProgramFiles:+$ProgramFiles/LLVM/bin}" "/c/Program Files/LLVM/bin"; do
      [ -n "$dir" ] && [ "$dir" != /bin ] || continue
      dir="$(pe_shell_path "$dir")"
      candidate="$dir/$name$EXE"
      if [ -x "$candidate" ]; then found="$candidate"; break; fi
    done
    [ -n "$found" ] || found="$(command -v "$name" 2>/dev/null || true)"
  fi
  [ -n "$found" ] || return 1
  if [ "$HOST_OS" = windows ] && [ -f "$found.exe" ]; then found="$found.exe"; fi
  printf '%s\n' "$found"
}

# Sets readobj_tool, llc_tool and clang_tool, each empty when the host has none that answers --version, and says
# which checks each absence leaves out.
pe_find_tools() {
  local config
  pe_llvm_bindir=""
  config="${LLVM_CONFIG:-}"
  [ -n "$config" ] || config="$(command -v llvm-config 2>/dev/null || command -v llvm-config-20 2>/dev/null || true)"
  if [ -n "$config" ]; then
    pe_llvm_bindir="$("$(pe_shell_path "$config")" --bindir 2>/dev/null | tr -d '\r' || true)"
    [ -z "$pe_llvm_bindir" ] || pe_llvm_bindir="$(pe_shell_path "$pe_llvm_bindir")"
  fi
  readobj_tool="$(pe_resolve_tool "${LLVM_READOBJ:-}" llvm-readobj || true)"
  llc_tool="$(pe_resolve_tool "${LLVM_LLC:-}" llc || true)"
  clang_tool="$(pe_resolve_tool "${CLANG:-}" clang || true)"
  if [ -n "$readobj_tool" ] && "$readobj_tool" --version >"$work/readobj.version" 2>&1; then
    printf 'llvm-readobj: %s; %s\n' "$(native_path "$readobj_tool")" "$(grep -m 1 -i 'version' "$work/readobj.version" | tr -d '\r')"
  else
    readobj_tool=""
    host_limited "llvm-readobj is unavailable; the comparisons with its listings are not run"
  fi
  # An llc or a clang counts only when it has the x86_64 target and writes COFF: a host's own may be built without.
  if [ -n "$llc_tool" ] && "$llc_tool" --version >"$work/llc.version" 2>&1 && grep -q 'x86-64' "$work/llc.version"; then
    printf 'llc: %s; %s\n' "$(native_path "$llc_tool")" "$(grep -m 1 -i 'version' "$work/llc.version" | tr -d '\r')"
  else
    llc_tool=""
  fi
  printf 'int pe_probe;\n' >"$work/probe.c"
  if [ -n "$clang_tool" ] && "$clang_tool" --version >"$work/clang.version" 2>&1 &&
     "$clang_tool" -c --target=x86_64-pc-windows-msvc -o "$(native_path "$work/probe.obj")" "$(native_path "$work/probe.c")" >"$work/probe.log" 2>&1; then
    printf 'clang: %s; %s\n' "$(native_path "$clang_tool")" "$(head -n 1 "$work/clang.version" | tr -d '\r')"
  else
    clang_tool=""
  fi
}

# pe_build_driver NAME SOURCE DIR: builds one driver with the hosted compiler; its log is DIR/NAME.build.
pe_build_driver() {
  mkdir -p "$3"
  "$HOSTED_COMPILER" build -o "$(native_path "$3/$1$EXE")" "$(native_path "$root/$2")" >"$3/$1.build" 2>&1
}

# pe_build_corpus DIR: compiles every sample and every object fixture for Windows with the hosted compiler, one
# object each. DIR/manifest lists the names that compiled; a source that does not compile is a failure.
pe_build_corpus() {
  local dir="$1" src name
  mkdir -p "$dir"
  : >"$dir/manifest"
  for src in samples/iyi/*.iyi bench/fixtures/native_obj/*.iyi bench/fixtures/native_elf/*.iyi bench/fixtures/native_pe/*.iyi; do
    [ -f "$src" ] || continue
    name="$(basename "$src" .iyi)"
    if ! "$HOSTED_COMPILER" build --cross-compile --target "$PE_TARGET" -o "$(native_path "$dir/$name.obj")" "$(native_path "$root/$src")" \
        >"$dir/$name.build" 2>"$dir/$name.err" || [ ! -f "$dir/$name.obj" ]; then
      fail "the hosted compiler does not compile $src for $PE_TARGET: $(head -n 1 "$dir/$name.err" | tr -d '\r')"
      continue
    fi
    printf '%s\n' "$name" >>"$dir/manifest"
  done
}

# pe_readobj_listing OBJECT: llvm-readobj's sections, symbols and relocations, without the line that names the file
# and without the bytes of a long section name's header field, which are `/` and its offset in the string table:
# the name is listed, and the writer's string table is laid out in its own order.
pe_readobj_listing() {
  "$readobj_tool" --sections --symbols --relocs "$(native_path "$1")" 2>&1 | tr -d '\r' |
    sed -e '/^File: /d' -e 's/^\( *Name: .*\) (2F [0-9A-F ]*)$/\1/'
}

# pe_c_object SOURCE OBJECT [FLAG...]: compiles one C fixture for Windows with clang.
pe_c_object() {
  local source="$1" object="$2"
  shift 2
  "$clang_tool" -c --target=x86_64-pc-windows-msvc -O1 -ffreestanding -fno-builtin "$@" \
    -o "$(native_path "$object")" "$(native_path "$source")" >"$object.clang" 2>&1
}

# pe_start_object DEST: translates the start code with the LLVM bridge (iyi-ir) and compiles the result to a COFF
# object with llc, or with clang where the LLVM has no llc. Returns 2, having said why, when the host has neither;
# returns 1, as a failure, when a tool that is there does not do its part.
pe_start_object() {
  local dest="$1" iyi_ir="$work/bin/iyi-ir$EXE" llvm_arg llvm_text
  local -a bridge_args=()
  if [ -z "$llc_tool" ] && [ -z "$clang_tool" ]; then
    host_limited "neither llc nor clang is available; the start code is not compiled, so the corpus is not linked"
    return 2
  fi
  if [ ! -x "$iyi_ir" ]; then
    if ! llvm_text=$(llvm_bridge_build_args); then
      host_limited "the LLVM bridge has no LLVM to build against; the start code is not compiled, so the corpus is not linked"
      return 2
    fi
    while IFS= read -r llvm_arg; do bridge_args+=("$llvm_arg"); done <<< "$llvm_text"
    mkdir -p "$work/bin"
    if ! "$HOSTED_COMPILER" build ${bridge_args[@]+"${bridge_args[@]}"} -o "$(native_path "$iyi_ir")" "$(native_path "$root/src/compiler/tools/ir.iyi")" >"$work/iyi-ir.build" 2>&1; then
      fail "iyi-ir does not build, the LLVM bridge that translates the start code; its log ends:"
      tail -n 20 "$work/iyi-ir.build" | sed 's/^/     /'
      return 1
    fi
  fi
  if ! "$iyi_ir" translate "$(native_path "$root/$PE_START_IR")" >"$dest.ll" 2>"$dest.translate"; then
    fail "iyi-ir does not translate $PE_START_IR: $(head -n 1 "$dest.translate" | tr -d '\r')"
    return 1
  fi
  if [ -n "$llc_tool" ]; then
    if ! "$llc_tool" -filetype=obj -O2 -o "$(native_path "$dest")" "$(native_path "$dest.ll")" >"$dest.cc" 2>&1; then
      fail "llc does not compile the start code: $(head -n 2 "$dest.cc" | tr -d '\r' | tr '\n' ' ')"
      return 1
    fi
  elif ! "$clang_tool" -c -O2 -Wno-override-module -o "$(native_path "$dest")" "$(native_path "$dest.ll")" >"$dest.cc" 2>&1; then
    fail "clang does not compile the start code: $(head -n 2 "$dest.cc" | tr -d '\r' | tr '\n' ' ')"
    return 1
  fi
}

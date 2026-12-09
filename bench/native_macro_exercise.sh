#!/bin/bash
# Macro sites in def bodies, and the target's flags (self-compile items A and B).
#
# A: `{{ @type.name.stringify }}` in a def body is expanded by the macro engine with the enclosing type as @type, as the
#    hosted compiler expands it. The native tool (the typed pipeline, no prelude, the host's own target) must run
#    typename_site equal to the hosted build: it exits with the size of the stringified name, so a wrong @type
#    moves the exit, and it calls no String method, so the builtin stand-ins build it. Gadget is a class, so the program
#    allocates through C's malloc, which every host's native link provides (on Windows from ucrtbase.dll).
# B: the declaration pass and the typed pipeline evaluate `flag?` against the TARGET's flags. The same source,
#    macro_target_flag, built to IR with no prelude for aarch64-apple-darwin and x86_64-unknown-linux-gnu takes each
#    target's branch: the linux IR holds "linux-branch" and the darwin IR holds "other-branch". With no prelude the
#    mutation below is decisive on every host: given the host's flags, one of the two targets takes the other's branch.
#
# Mutations are made to the SOURCE with bench/lib/mutation.sh; each must be caught: B takes the host's flags for the
# target (one target's IR takes the other's branch).
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bin/iyi"
NATIVE_SRC="$REPO/src/compiler/tools/compile_native.iyi"
COMPILER_SRC="$REPO/src/compiler/compiler.iyi"
TARGET_FIX="$REPO/bench/fixtures/macro_target_flag.iyi"
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/native_signature.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-macro-exercise.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
status=0

# The native back end builds for the host's own target, so the executable it writes runs here.
case "$HOST_ID" in
  darwin-arm64) NATIVE_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) NATIVE_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) NATIVE_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac

# site_exit EXE: retain normal exits 0..255 and distinguish signals and timeouts.
site_exit() {
  python3 - "$1" <<'PY'
import subprocess, sys
try:
    result = subprocess.run([sys.argv[1]], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, timeout=30)
    print(result.returncode if result.returncode >= 0 else "signal:" + str(-result.returncode))
except (OSError, subprocess.TimeoutExpired) as error:
    print("invalid:" + str(error))
PY
}

echo "== 1. build the native tool (compile_native.iyi) with ./bin/iyi"
if ! "$IYI" build -o "$WORK_NATIVE/bin/native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/bin/native.build.log" 2>&1; then
  echo "FAIL: ./bin/iyi could not build $NATIVE_SRC; the build said:"
  cat "$WORK/bin/native.build.log"
  exit 1
fi
echo "   built the native tool from $NATIVE_SRC"

echo "== 2. A: {{ @type.name.stringify }} in a def body: hosted build and the native tool"
SITE_FIX="$REPO_NATIVE/bench/fixtures/typename_site.iyi"
# The fixture carries its own @[Unsafe] header (the hosted checker requires it for a C fun), so the reference is built as written.
# Its fun main replaces the runtime's start, so the owned collector's heap is never set up and the first
# allocation faults; the reference takes -Dgc_none, whose bump allocator needs no start.
hosted_rc="missing"
if "$IYI" build -Dgc_none -o "$WORK_NATIVE/site_hosted$EXE" "$SITE_FIX" >"$WORK/site_hosted.log" 2>&1; then
  hosted_rc=$(site_exit "$WORK/site_hosted$EXE")
else
  echo "FAIL: the hosted compiler could not build the fixture: $(awk '/^Error/ { print; exit }' "$WORK/site_hosted.log")"
  status=1
fi
case "$hosted_rc" in
  ""|*[!0-9]*)
    echo "FAIL: hosted macro-site fixture did not exit normally: $hosted_rc"
    hosted_rc="missing"
    status=1
    ;;
esac
native_rc="missing"
site_rc=0
(cd "$WORK" && "$WORK/bin/native$EXE" "$SITE_FIX" -o "$WORK_NATIVE/site_native$EXE" --target "$NATIVE_TARGET" >"$WORK/site_native.log" 2>&1) || site_rc=$?
if [ "$site_rc" -eq 0 ]; then
  if [ "$HOST_OS" = darwin ] && ! native_signature_ok "$WORK/site_native"; then
    status=1
  else
    native_rc=$(site_exit "$WORK/site_native$EXE")
  fi
  echo "   hosted exit $hosted_rc, native exit $native_rc"
  if [ "$hosted_rc" = 6 ] && [ "$native_rc" = "$hosted_rc" ]; then
    echo "   native run equal to the hosted build: typename_site (exit 6, the size of \"Gadget\")"
  else
    echo "FAIL: native run differs from the hosted build's exit 6: typename_site"
    status=1
  fi
else
  echo "FAIL: the native tool did not build typename_site (exit $site_rc)"
  cat "$WORK/site_native.log"
  status=1
fi

# target_branches TOOL: builds macro_target_flag to IR for each target with TOOL. Prints decisive when a target takes
# the other target's branch. Returns 0 when each takes its own, 1 when one takes the other's, 2 when an IR is missing.
target_branches() {
  local tool="$1" triple ir
  for triple in aarch64-apple-darwin x86_64-unknown-linux-gnu; do
    ir="$WORK/target_$triple.ir"
    rm -f "$ir"
    "$tool" "$(native_path "$TARGET_FIX")" -o "$(native_path "$ir")" --emit ir --target "$triple" >"$ir.log" 2>&1
    if [ ! -s "$ir" ]; then
      echo "no IR for $triple: $(awk '/fail:|Error|iyi-compile-native/ { print; exit }' "$ir.log")"
      return 2
    fi
    echo "   $triple: linux-branch in IR $(grep -c 'linux-branch' "$ir"), other-branch in IR $(grep -c 'other-branch' "$ir")"
  done
  local linux_ir="$WORK/target_x86_64-unknown-linux-gnu.ir" darwin_ir="$WORK/target_aarch64-apple-darwin.ir"
  if grep -q 'linux-branch' "$linux_ir" && ! grep -q 'other-branch' "$linux_ir" \
     && grep -q 'other-branch' "$darwin_ir" && ! grep -q 'linux-branch' "$darwin_ir"; then
    return 0
  fi
  echo "decisive: a target took the other target's branch"
  return 1
}

echo "== 3. B: flag?(:linux) takes the target's branch"
if target_branches "$WORK/bin/native$EXE"; then
  echo "   each target takes its own branch"
else
  echo "FAIL: a target did not take its own branch"
  status=1
fi


typed_fixtures_ok=1
echo "== Native typed macro fixtures"
for name in macro_def_shadows_macro macro_def_shadows_toplevel macro_typenode_ancestors macro_array_any macro_array_map macro_tuple_map_splat macro_range_map macro_lookup_arity macro_typeof_prelude; do
  fixture="$REPO/bench/fixtures/$name.iyi"
  if ! "$IYI" run "$(native_path "$fixture")" >"$WORK/$name.hosted" 2>"$WORK/$name.hosted.err"; then
    echo "FAIL: hosted $name"
    typed_fixtures_ok=0
    status=1
    continue
  fi
  if [ "$HOST_ID" != darwin-arm64 ]; then
    if ! "$WORK/bin/native$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$name.ir" --pipeline typed --prelude --probe-phase --emit ir >"$WORK/$name.build" 2>&1 || [ ! -s "$WORK/$name.ir" ]; then
      echo "FAIL: native typed IR $name"
      cat "$WORK/$name.build"
      typed_fixtures_ok=0
      status=1
    fi
    continue
  fi
  if ! "$WORK/bin/native$EXE" "$(native_path "$fixture")" -o "$WORK_NATIVE/$name.native" --pipeline typed --prelude --probe-phase >"$WORK/$name.build" 2>&1; then
    echo "FAIL: native build $name"
    cat "$WORK/$name.build"
    typed_fixtures_ok=0
    status=1
    continue
  fi
  if ! native_signature_ok "$WORK/$name.native" || ! "$WORK/$name.native" >"$WORK/$name.out" 2>"$WORK/$name.err"; then
    echo "FAIL: native run $name"
    typed_fixtures_ok=0
    status=1
    continue
  fi
  if ! cmp -s "$WORK/$name.hosted" "$WORK/$name.out"; then
    echo "FAIL: output differs for $name"
    typed_fixtures_ok=0
    status=1
  else
    echo "  $name: native output matches hosted"
  fi
done

echo "== 4. mutations: each must be caught by a check that fails on the mutated source"
mut_run=0
mut_caught=0
mut_limited=0

check_typed_macro_fixture() {
  local name="$1" rc=0
  if ! "$IYI" build -o "$WORK_NATIVE/bin/native_mut$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" >"$WORK/native_mut.build" 2>&1; then
    cat "$WORK/native_mut.build"
    return 2
  fi
  native_signature_ok "$WORK/bin/native_mut$EXE" || return 2
  "$WORK/bin/native_mut$EXE" "$REPO_NATIVE/bench/fixtures/$name.iyi" -o "$WORK_NATIVE/native_mut_result" \
    --pipeline typed --prelude --probe-phase >"$WORK/native_mut_result.out" 2>"$WORK/native_mut_result.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$name" = macro_typeof_prelude ] &&
       expected_refusal "$rc" "$WORK/native_mut_result.err" src/compiler/semantic/main_visitor.iyi \
         "^read before assignment to local variable 'items'$" &&
       grep -Eq '^bodies: refused at .*/macro_typeof_prelude\.iyi:8:6$' "$WORK/native_mut_result.out" &&
       grep -Fxq "bodies: fail: read before assignment to local variable 'items'" "$WORK/native_mut_result.out" &&
       grep -Fxq 'reached: declarations' "$WORK/native_mut_result.out"; then
      echo "decisive: $name refused the fixture's local after the baseline passed"
      return 1
    fi
    cat "$WORK/native_mut_result.out" "$WORK/native_mut_result.err"
    return 2
  fi
  native_signature_ok "$WORK/native_mut_result" || return 2
  if ! "$WORK/native_mut_result" >"$WORK/native_mut.out" 2>"$WORK/native_mut.err"; then
    cat "$WORK/native_mut.err"
    return 2
  fi
  if cmp -s "$WORK/$name.hosted" "$WORK/native_mut.out"; then return 0; fi
  echo "decisive: $name output differs from the hosted compiler"
  return 1
}
if [ "$typed_fixtures_ok" -ne 1 ]; then
  echo "FAIL: typed macro mutation proofs skipped because their unmutated fixtures failed"
  status=1
elif [ "$HOST_ID" = darwin-arm64 ]; then

mut_run=$((mut_run + 1))
prove_mutation "a local def fails to stop macro lookup" "$REPO/src/compiler/semantic/top_level.iyi" \
  'return true if @defs.has_key?(call.name)' 'return true if false' \
  -- check_typed_macro_fixture macro_def_shadows_toplevel && mut_caught=$((mut_caught + 1)) || status=1

mut_run=$((mut_run + 1))
prove_mutation "macro overload ignores required argument count" "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false if named.nil? && call.args.size < min' '    nil' \
  -- check_typed_macro_fixture macro_lookup_arity && mut_caught=$((mut_caught + 1)) || status=1

mut_run=$((mut_run + 1))
prove_mutation "ancestor list loses its parents" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '    owner.parents.each do |parent|
      add_ancestor(parent, facts)' '    owner.parents.each do |parent|
      nil' \
  -- check_typed_macro_fixture macro_typenode_ancestors && mut_caught=$((mut_caught + 1)) || status=1

mut_run=$((mut_run + 1))
prove_mutation "the enclosing type loses its methods" "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '      collect_methods(owner.as(ModuleType), facts.methods)' '      nil' \
  -- check_typed_macro_fixture macro_typenode_ancestors && mut_caught=$((mut_caught + 1)) || status=1

mut_run=$((mut_run + 1))
prove_mutation "ancestor methods are omitted" "$REPO/src/compiler/macros/methods.iyi" \
  '            ancestor.methods.each { |item| ancestor_facts.methods << item }' '            nil' \
  -- check_typed_macro_fixture macro_typenode_ancestors && mut_caught=$((mut_caught + 1)) || status=1

mut_run=$((mut_run + 1))
prove_mutation "typeof fails to restore local types" "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '    visitor.vars[name] = t' '    nil' \
  -- check_typed_macro_fixture macro_typeof_prelude && mut_caught=$((mut_caught + 1)) || status=1
else
  while IFS= read -r mutation; do
    mut_limited=$((mut_limited + 1))
    host_limited "typed macro mutation: $mutation requires native Mach-O execution on macOS arm64"
  done <<'LIMITED'
a local def fails to stop macro lookup
macro overload ignores required argument count
ancestor list loses its parents
the enclosing type loses its methods
ancestor methods are omitted
typeof fails to restore local types
LIMITED
fi

# The check fails (is caught) when one target's IR takes the other target's branch.
check_target_flags() {
  if ! "$IYI" build -o "$WORK_NATIVE/bin/native_mut_flags$EXE" "$(native_path "$NATIVE_SRC")" >"$WORK/bin/native_mut_flags.build.log" 2>&1; then
    cat "$WORK/bin/native_mut_flags.build.log"
    return 2
  fi
  target_branches "$WORK/bin/native_mut_flags$EXE"
}
mut_run=$((mut_run + 1))
if prove_mutation "the typed pipeline takes the host's flags for the target" "$COMPILER_SRC" \
    '    flags = MacroTargetFlags.for_triple(triple, @config.release ? ["release"] : [] of String)' \
    '    flags = MacroTargetFlags.host(@config.release ? ["release"] : [] of String)' -- check_target_flags; then
  mut_caught=$((mut_caught + 1))
else
  status=1
fi

echo "  Mutation summary: $mut_caught/$mut_run attempted caught; $mut_limited host-limited"
if [ "$mut_caught" -ne "$mut_run" ]; then status=1; fi

echo
if [ "$status" -eq 0 ]; then
  echo "ALL NATIVE MACRO CHECKS PASSED!"
else
  echo "SOME NATIVE MACRO CHECKS FAILED"
fi
exit "$status"

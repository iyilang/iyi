# Shared setup for bench/selfhost_bodies_{1,2,3,4}_exercise.sh. The body gate
# was split so its checks can run on separate shards. Each check and mutation
# proof belongs to one part; only part 1 writes bench/selfhost_bodies.floor.
#
# Sourced by each part after `set -u`, `set -o pipefail` and REPO. It builds
# the hosted oracle and the port's typed dump, and defines mutation helpers,
# the shared type-lookup probe, bodies_at_floor, typed_fixture_at_floor and
# bodies_verdict.
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
cd "$REPO" || exit 1
# The hosted compiler that builds the port's tools: this checkout's, or the one IYI_COMPILER names.
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
export IYI_PATH="$REPO_NATIVE/src"
CRYSTAL="$REPO/bench/lib/hosted"
FLOOR_FILE="$REPO/bench/selfhost_bodies.floor"
RAISE="${BODIES_RAISE:-0}"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
LC_ALL=C
export LC_ALL
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
trap 'rm -rf "$WORK"' EXIT INT TERM
ORACLE="$WORK/oracle$EXE"
TYPED="$WORK/typed_dump$EXE"
RESULTS="$WORK/results.tsv"
status=0
: > "$RESULTS"

echo "== 1. Building the hosted compiler's oracle and the port's typed dump"
CRYSTAL_PATH="$REPO_NATIVE/src" IYI_CONFIG_PATH="$REPO_NATIVE/src" "$CRYSTAL" build -Di_know_what_im_doing \
  -o "$(native_path "$ORACLE")" "$REPO_NATIVE/bench/selfhost_typed_oracle.cr" > "$WORK/oracle_build.log" 2>&1 \
  || { cat "$WORK/oracle_build.log"; echo "FAILED to build the oracle"; exit 1; }
"$IYI" build -o "$(native_path "$TYPED")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/typed_build.log" 2>&1 \
  || { cat "$WORK/typed_build.log"; echo "FAILED to build src/compiler/tools/typed_dump.iyi"; exit 1; }
echo "  built"

. "$REPO/bench/lib/mutation.sh"
MUT_TD="$WORK/mut_typed_dump$EXE"
# The mutation runner displays only the tail; fd 9 preserves full build logs.
exec 9>&1
body_build_failed() {
  echo "INVALID MUTANT: hosted compiler build failed" >&9
  cat "$1" >&9
  return 2
}
# Keep the check's actual assertion in the mutation result. An unrecognized
# failure is invalid: an exit status by itself is not a behavioral observation.
body_mutation_check() {
  local label="$1" rc=0 detail
  shift
  ( set -x; "$@" ) > "$WORK/body_check.out" 2> "$WORK/body_check.trace" || rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^decisive: ' "$WORK/body_check.out"; then
    awk -v label="$label" '/^decisive: / { sub(/^decisive: /, ""); print "decisive: " label "; " $0; next } { print }' "$WORK/body_check.out"
    return 1
  fi
  cat "$WORK/body_check.out"
  [ "$rc" -eq 1 ] || return "$rc"
  detail=$(awk '
    /^[+]+ / {
      line = $0
      sub(/^[+]+ /, "", line)
      if (line ~ /^(return |local |rc=|set [+-]x)/) next
      last = line
    }
    END { print last }
  ' "$WORK/body_check.trace")
  case "$detail" in
    "'[' "*|"["\ *|"grep "*|"diff "*|"awk "*)
      echo "decisive: $label; failed assertion: $detail"
      return 1
      ;;
  esac
  echo "INVALID PROOF: $label did not report a behavioral assertion" >&9
  cat "$WORK/body_check.trace" >&9
  return 2
}


# Mutation callbacks are only evidence after their clean assertion passes.
body_prove() {
  local prover="$1"
  shift
  local original=("$@")
  if mutation_leaves "${original[0]}"; then
    echo "    $MUTATION_LEFT_BY leaves: ${original[0]}"
    return 0
  fi
  if [ "${MUTATION_SKIP:-0}" = 1 ]; then
    "$prover" "${original[@]}"
    return $?
  fi
  local prefix=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do prefix+=("$1"); shift; done
  [ "$#" -gt 1 ] || { echo "INVALID PROOF: missing callback" >&9; return 1; }
  shift
  # A clean baseline is a check of the clean sources and the fixtures: the same check on the same bytes answers the same,
  # so a proof whose check command was passed clean on these very sources and fixtures does not run it again (a mark is
  # left per check command and digest of src/ and bench/; BODY_BASELINE_CACHE=0 runs every baseline as before).
  local base_key="" base_mark=""
  if [ "${BODY_BASELINE_CACHE:-1}" = 1 ]; then
    base_key="$(printf '%s\n' "$@")
$(mutation_tree_digest "$REPO/src" "$REPO/bench")"
    base_mark="$WORK/baseline.$(printf '%s' "$base_key" | cksum | awk '{ print $1 }')"
  fi
  if [ -n "$base_mark" ] && [ -f "$base_mark" ] && [ "$(cat "$base_mark")" = "$base_key" ]; then
    :
  elif ! ( "$@" ) > "$WORK/body_baseline.log" 2>&1; then
    echo "INVALID PROOF: clean baseline failed for ${original[0]}" >&9
    cat "$WORK/body_baseline.log" >&9
    return 1
  elif [ -n "$base_mark" ]; then
    printf '%s' "$base_key" > "$base_mark"
  fi
  "$prover" "${prefix[@]}" -- body_mutation_check "${original[0]}" "$@"
}

# Probe assertions are caught only for their own named assertion and source
# site. A signal or another panic is an invalid proof.
body_assertion_probe() {
  local site="$1" message="$2" rc=0
  shift 2
  "$@" > "$WORK/body_assertion.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && return 0
  if [ "$rc" -eq 1 ] &&
     grep -E "^iyi: panic: ($message)$" "$WORK/body_assertion.log" > "$WORK/body_assertion.match" &&
     grep -Eq "$site" "$WORK/body_assertion.log"; then
    echo "decisive: $(awk 'NR == 1 { sub(/^iyi: panic: /, ""); print; exit }' "$WORK/body_assertion.match")"
    return 1
  fi
  echo "INVALID MUTANT: probe failed outside its assertion" >&9
  cat "$WORK/body_assertion.log" >&9
  return 2
}
type_lookup_at_expected() {
  if ! "$IYI" build -o "$WORK_NATIVE/type_lookup_probe$EXE" "$REPO_NATIVE/bench/selfhost_type_lookup_probe.iyi" > "$WORK/type_lookup_probe.build.log" 2>&1; then
    body_build_failed "$WORK/type_lookup_probe.build.log"
    return $?
  fi
  body_assertion_probe 'selfhost_type_lookup_probe\.iyi:(17|20)' \
    'written class must be virtual|static array lookup lost element or size' "$WORK/type_lookup_probe$EXE"
}
# Rebuilds the typed dump from the patched source and checks the lib-call and jump fixtures
# still reach their floors. Returns non-zero when a fixture falls below its floor.
bodies_at_floor() {
  if ! "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1; then
    body_build_failed "$WORK/mut_build.log"
    return $?
  fi
  for name in sem_bodies_jumps sem_bodies_libcall sem_bodies_self_return sem_bodies_instance_cache sem_bodies_generic_ivar sem_bodies_import_scope sem_bodies_import_later sem_bodies_block_context sem_bodies_block_output sem_bodies_global_fun sem_bodies_magic_constant sem_bodies_fun_splice sem_bodies_block_nil_value sem_bodies_trait_def sem_bodies_trait_requirement sem_bodies_proc_literal sem_bodies_proc_scope sem_bodies_class_method_constant sem_bodies_flow_truthy sem_bodies_flow_nil sem_bodies_flow_is_a sem_bodies_flow_early_exit sem_bodies_splat_restriction sem_bodies_generic_pointer_restriction sem_bodies_interpolation sem_bodies_union_restriction sem_bodies_pointer_set sem_bodies_nil_return sem_bodies_noreturn_declared sem_bodies_owner_typeof sem_bodies_enum_member sem_bodies_union_generic sem_bodies_virtual_lookup sem_bodies_receiver_order sem_bodies_unit_scope sem_bodies_unit_scope_inferred sem_bodies_proc_splat sem_bodies_pack_splat sem_bodies_imported_restriction sem_bodies_setter_value sem_bodies_return_contract; do
    fixture="$REPO/bench/fixtures/$name.iyi"
    rel="bench/fixtures/$name.iyi"
    if [ "$name" = "sem_bodies_pointer_set" ]; then
      "$ORACLE" --bare "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
    else
      "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
    fi
    "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
    matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
    floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE" 2>/dev/null)
    if [ "$matched" -lt "${floor:-0}" ]; then
      echo "decisive: $rel matched $matched records, below $floor"
      return 1
    fi
  done
  fixture="$REPO/bench/fixtures/sem_bodies_class_var_initializer.iyi"
  rel="bench/fixtures/sem_bodies_class_var_initializer.iyi"
  "$ORACLE" "$(native_path "$fixture")" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mo.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | sort > "$WORK/mp.txt" || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  matched=$(comm -12 "$WORK/mo.txt" "$WORK/mp.txt" | wc -l | tr -d ' ')
  floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE" 2>/dev/null)
  if [ "$matched" -lt "${floor:-0}" ]; then
    echo "decisive: $rel matched $matched records, below $floor"
    return 1
  fi
  count=$("$MUT_TD" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_instance_cache.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | awk '/^typed instances:/ { print $3 }') || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  [ "${count:-}" = 3 ] || return 1
  fsc=$("$MUT_TD" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_fun_splice.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | awk '/^typed instances:/ { print $3 }') || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  [ "${fsc:-}" = 1 ] || return 1
  proc_count=$("$MUT_TD" --instances "$REPO_NATIVE/bench/fixtures/sem_bodies_proc_scope.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | awk '/^typed instances:/ { print $3 }') || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  [ "${proc_count:-}" = 6 ] || return 1
  refused_count=$("$MUT_TD" --instances "$REPO_NATIVE/bench/fixtures/bodies_refused_cache.iyi" "$REPO_NATIVE/src" 2>"$WORK/body_mut_run.err" | awk '/^typed instances:/ { print $3 }') || { cat "$WORK/body_mut_run.err" >&9; return 2; }
  [ "${refused_count:-}" = 1 ] || return 1
  return 0
}
# Check one fixture's typed records rather than letting an unrelated prelude
# body make a semantic mutation panic before the fixture is observed.
typed_fixture_at_floor() {
  "$IYI" build -o "$(native_path "$MUT_TD")" "$REPO_NATIVE/src/compiler/tools/typed_dump.iyi" > "$WORK/mut_build.log" 2>&1 || { body_build_failed "$WORK/mut_build.log"; return $?; }
  local fixture="$1" rel floor matched
  rel="bench/fixtures/$(basename "$fixture")"
  "$ORACLE" "$(native_path "$fixture")" >"$WORK/typed_fixture.hosted" 2>"$WORK/typed_fixture.hosted.err" || { cat "$WORK/typed_fixture.hosted.err" >&9; return 2; }
  "$MUT_TD" "$(native_path "$fixture")" "$REPO_NATIVE/src" >"$WORK/typed_fixture.port" 2>"$WORK/typed_fixture.port.err" || { cat "$WORK/typed_fixture.port.err" >&9; return 2; }
  sort "$WORK/typed_fixture.hosted" >"$WORK/typed_fixture.hosted.sorted"
  sort "$WORK/typed_fixture.port" >"$WORK/typed_fixture.port.sorted"
  matched=$(comm -12 "$WORK/typed_fixture.hosted.sorted" "$WORK/typed_fixture.port.sorted" | wc -l | tr -d ' ')
  floor=$(awk -v r="$rel" '$1 == r { print $2 }' "$FLOOR_FILE")
  if [ -z "$floor" ]; then echo "INVALID PROOF: missing fixture floor for $rel" >&9; return 2; fi
  if [ "$matched" -lt "$floor" ]; then
    echo "decisive: $rel matched $matched records, below $floor"
    return 1
  fi
  return 0
}
MAIN_VISITOR="$REPO/src/compiler/semantic/main_visitor.iyi"
bodies_verdict() {
  if [ "$status" -eq 0 ]; then
    echo
    echo "== ALL BODY FIXTURES AT THEIR FLOORS"
  else
    echo
    echo "== SOME BODY FIXTURE CHECKS FAILED"
  fi
  exit "$status"
}

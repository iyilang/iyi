#!/usr/bin/env bash
# Compare both entry expressions and reachable specialized method bodies with
# the hosted semantic pass. The ordinary typed oracle walks uninstantiated Defs,
# so the body oracle follows Call#target_defs and the port walks typed_instances.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
cd "$REPO" || exit 1
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
REPO_NATIVE="$(native_path "$REPO")"
WORK_NATIVE="$(native_path "$WORK")"
FLOOR="$REPO/bench/selfhost_typed_bodies.floor"
EXCEPTIONS="$REPO/bench/selfhost_typed_bodies_exceptions.tsv"
IYI="$REPO/bin/iyi"
HOSTED_COMPILER="$REPO/bin/crystal"
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
llvm_bridge_text=$(llvm_bridge_build_args) || exit 1
IYI_TYPED_ORACLE_FLAGS=$(printf '%s\n' "$llvm_bridge_text" | awk '/^-D/ {sub(/^-D/, ""); printf "%s ", $0}')
IYI_TYPED_DEFINES=$(printf '%s\n' "$llvm_bridge_text" | awk '/^-D/ {printf "%s ", $0}')
export IYI_TYPED_ORACLE_FLAGS

build_host() {
  local source="$1" output="$2"
  LLVM_CONFIG="${LLVM_CONFIG:-$(command -v llvm-config || true)}" \
    CRYSTAL_PATH="$REPO_NATIVE/src" IYI_CONFIG_PATH="$REPO_NATIVE/src" \
    "$HOSTED_COMPILER" build -Di_know_what_im_doing -o "$WORK_NATIVE/$output$EXE" \
    "$REPO_NATIVE/bench/$source" > "$WORK/$output.build" 2>&1 || {
      echo "FAIL: hosted $output did not build"
      awk 'NR <= 50 {print}' "$WORK/$output.build"
      return 1
    }
}
build_port() {
  local source="$1" output="$2"
  "$IYI" build -o "$WORK_NATIVE/$output$EXE" "$REPO_NATIVE/$source" > "$WORK/$output.build" 2>&1 || {
    echo "FAIL: port $output did not build"
    awk 'NR <= 50 {print}' "$WORK/$output.build"
    return 1
  }
}

# A host-specific measurement, when present, replaces the common row. Both
# production comparisons and the floor mutation proofs use this same check.
floor_row() {
  awk -F '\t' -v name="$2" -v host="$HOST_OS" '
    $1 == name {base=$0}
    $1 == name "@" host {specific=$0}
    END {if (specific != "") print specific; else print base}
  ' "$1"
}
check_floor() {
  local floor_file="$1" name="$2" rn="$3" rm="$4" bn="$5" bm="$6"
  local row key mode rf rmf bf bmf failed=0
  row=$(floor_row "$floor_file" "$name")
  if [ -z "$row" ]; then
    echo "  NO FLOOR: $name"
    return 2
  fi
  IFS=$'\t' read -r key mode rf rmf bf bmf <<< "$row"
  if [ "$rn" -lt "$rf" ] || [ "$rm" -lt "$rmf" ] || [ "$bn" -lt "$bf" ] || [ "$bm" -lt "$bmf" ]; then
    echo "  BELOW FLOOR: $name entry $rm/$rn (floor $rmf/$rf), body $bm/$bn (floor $bmf/$bf)"
    failed=1
  fi
  if [ "$rn" -gt "$rf" ] || [ "$rm" -gt "$rmf" ] || [ "$bn" -gt "$bf" ] || [ "$bm" -gt "$bmf" ]; then
    echo "  RAISE THE FLOOR: $name entry $rm/$rn (floor $rmf/$rf), body $bm/$bn (floor $bmf/$bf)"
    failed=1
  fi
  return "$failed"
}

echo '== 1. Building hosted and port entry, body and type-query drivers'
build_host selfhost_typed_oracle.cr entry-oracle || exit 1
build_host selfhost_typed_bodies_oracle.cr body-oracle || exit 1
build_host selfhost_semantic_types_oracle.cr types-oracle || exit 1
build_port src/compiler/tools/typed_dump.iyi entry-port || exit 1
build_port bench/fixtures/typed_bodies_dump.iyi body-port || exit 1
build_port bench/selfhost_semantic_types_exercise.iyi types-port || exit 1
echo '  built: three hosted oracles and three port drivers'

# The inventory must cover each fixture exactly once. Adding or removing a
# fixture, duplicating a row, or silently dropping a failing oracle is an error.
for fixture in "$REPO"/bench/fixtures/sem_bodies_*.iyi "$REPO"/bench/fixtures/sem_arms_*.iyi; do
  [ -f "$fixture" ] || { echo "FAIL: missing fixture family: $fixture"; exit 1; }
  basename "$fixture"
done | sort > "$WORK/inventory"
awk -F '\t' '!/^#/ && NF {
  parts = split($1, keys, "@")
  if (NF != 6 || ($2 != "bare" && $2 != "prelude" && $2 != "cr") ||
      $3 !~ /^[0-9]+$/ || $4 !~ /^[0-9]+$/ || $5 !~ /^[0-9]+$/ || $6 !~ /^[0-9]+$/ ||
      parts > 2 || (parts == 2 && keys[2] != "darwin" && keys[2] != "linux" && keys[2] != "windows") || seen[$1]++) {
    print "invalid or duplicate floor row: " $0 > "/dev/stderr"; bad=1
  }
  if (parts == 1) {base[keys[1]]=1; print keys[1]}
  else overrides[$1]=keys[1]
} END {
  for (override in overrides) if (!(overrides[override] in base)) {
    print "host floor without common row: " override > "/dev/stderr"; bad=1
  }
  exit bad
}' "$FLOOR" > "$WORK/floor-names" || exit 1
awk -F '\t' '!/^#/ && NF {
  if (NF != 3 || $2 == "" || $3 == "") {
    print "invalid exception row: " $0 > "/dev/stderr"; bad=1
  }
  print $1
} END {exit bad}' "$EXCEPTIONS" > "$WORK/exception-names" || exit 1
sort "$WORK/floor-names" "$WORK/exception-names" > "$WORK/listed"
if ! diff -u "$WORK/inventory" "$WORK/listed"; then
  echo 'FAIL: each fixture needs exactly one floor or documented exception'
  exit 1
fi

echo
echo '== 2. Entry and instantiated-body typed-node parity'
status=0
bodies=0
arms=0
compared=0
excluded=0
entry_nodes=0
entry_matched=0
body_nodes=0
body_matched=0
no_body=0
zero_body_matches=0
proof_name=""
proof_key=""
while IFS= read -r name; do
  case "$name" in sem_bodies_*) bodies=$((bodies + 1)) ;; sem_arms_*) arms=$((arms + 1)) ;; esac
  fixture="$REPO/bench/fixtures/$name"
  row=$(floor_row "$FLOOR" "$name")
  if [ -z "$row" ]; then
    expected=$(awk -F '\t' -v n="$name" '$1 == n {print $2; exit}' "$EXCEPTIONS")
    reason=$(awk -F '\t' -v n="$name" '$1 == n {print $3; exit}' "$EXCEPTIONS")
    rc=0
    "$WORK/entry-oracle$EXE" "$(native_path "$fixture")" > "$WORK/skip.out" 2> "$WORK/skip.err" || rc=$?
    if [ "$rc" -ne 2 ] || ! awk -v expected="$expected" 'index($0, expected) {found=1} END {exit !found}' "$WORK/skip.err"; then
      echo "  FAIL: $name oracle exception changed (exit $rc); expected $expected"
      awk 'NR <= 2 {print}' "$WORK/skip.err"
      status=1
    else
      echo "  excluded $name: $reason"
      excluded=$((excluded + 1))
    fi
    continue
  fi
  IFS=$'\t' read -r floor_key mode root_floor root_match_floor body_floor body_match_floor <<< "$row"
  oracle_flag=""
  port_flag=""
  case "$mode" in
    bare) oracle_flag=--bare ;;
    prelude) port_flag=--with-prelude ;;
    cr)
      # The existing semantic gate uses a .cr copy for the written ensure,
      # which the hosted compiler intentionally rejects in .iyi sources.
      fixture="$WORK/${name%.iyi}.cr"
      cp "$REPO/bench/fixtures/$name" "$fixture" || exit 1
      oracle_flag=--bare ;;
  esac
  native_fixture="$(native_path "$fixture")"
  if ! "$WORK/entry-oracle$EXE" $oracle_flag "$native_fixture" > "$WORK/entry.host" 2> "$WORK/entry.host.err"; then
    echo "  FAIL: entry oracle $name: $(awk 'NR==1 {print}' "$WORK/entry.host.err")"
    status=1; continue
  fi
  if ! "$WORK/entry-port$EXE" $IYI_TYPED_DEFINES $port_flag "$native_fixture" "$REPO_NATIVE/src" > "$WORK/entry.port" 2> "$WORK/entry.port.err"; then
    echo "  FAIL: entry port $name: $(awk 'NR==1 {print}' "$WORK/entry.port.err")"
    status=1; continue
  fi
  if ! "$WORK/body-oracle$EXE" $oracle_flag "$native_fixture" > "$WORK/body.host" 2> "$WORK/body.host.err"; then
    echo "  FAIL: body oracle $name: $(awk 'NR==1 {print}' "$WORK/body.host.err")"
    status=1; continue
  fi
  if ! "$WORK/body-port$EXE" $IYI_TYPED_DEFINES $port_flag "$native_fixture" "$REPO_NATIVE/src" > "$WORK/body.port" 2> "$WORK/body.port.err"; then
    echo "  FAIL: body port $name: $(awk 'NR==1 {print}' "$WORK/body.port.err")"
    status=1; continue
  fi
  sort "$WORK/entry.host" > "$WORK/host.sorted"
  sort "$WORK/entry.port" > "$WORK/port.sorted"
  rn=$(wc -l < "$WORK/host.sorted" | tr -d ' ')
  rm=$(comm -12 "$WORK/host.sorted" "$WORK/port.sorted" | wc -l | tr -d ' ')
  sort "$WORK/body.host" > "$WORK/host.sorted"
  sort "$WORK/body.port" > "$WORK/port.sorted"
  bn=$(wc -l < "$WORK/host.sorted" | tr -d ' ')
  bm=$(comm -12 "$WORK/host.sorted" "$WORK/port.sorted" | wc -l | tr -d ' ')
  printf '  %-48s %-7s entry %s/%s (floor %s/%s) body %s/%s (floor %s/%s)\n' \
    "$name" "$mode" "$rm" "$rn" "$root_match_floor" "$root_floor" "$bm" "$bn" "$body_match_floor" "$body_floor"
  check_floor "$FLOOR" "$name" "$rn" "$rm" "$bn" "$bm" || status=1
  if [ -z "$proof_name" ] && [ "$rn" -gt 0 ] && [ "$rm" -gt 0 ] && [ "$bn" -gt 0 ] && [ "$bm" -gt 0 ]; then
    proof_name="$name"; proof_key="$floor_key"
    proof_rn="$rn"; proof_rm="$rm"; proof_bn="$bn"; proof_bm="$bm"
  fi
  compared=$((compared + 1))
  entry_nodes=$((entry_nodes + rn)); entry_matched=$((entry_matched + rm))
  body_nodes=$((body_nodes + bn)); body_matched=$((body_matched + bm))
  [ "$bn" -eq 0 ] && no_body=$((no_body + 1))
  [ "$bm" -eq 0 ] && zero_body_matches=$((zero_body_matches + 1))
done < "$WORK/inventory"
echo "  fixtures: $bodies sem_bodies, $arms sem_arms; $compared compared, $excluded documented oracle refusals"
echo "  entry nodes: $entry_matched matched of $entry_nodes hosted"
echo "  instantiated body nodes: $body_matched matched of $body_nodes hosted; $no_body fixtures have no hosted body nodes, $zero_body_matches have no body matches"
if [ "$compared" -eq 0 ] || [ "$body_nodes" -eq 0 ] || [ "$body_matched" -eq 0 ] || \
   [ $((compared + excluded)) -ne $((bodies + arms)) ]; then
  echo 'FAIL: the fixture inventory did not produce a complete comparison'
  status=1
fi

echo
echo '== 3. Exact regression fixtures'
FLOW="$REPO_NATIVE/bench/fixtures/typed_bodies_flow.iyi"
MERGE="$REPO_NATIVE/bench/fixtures/typed_bodies_merge.iyi"
"$WORK/entry-oracle$EXE" --bare "$FLOW" > "$WORK/flow-entry.host" 2> "$WORK/flow-entry.host.err" || exit 1
"$WORK/entry-port$EXE" $IYI_TYPED_DEFINES "$FLOW" "$REPO_NATIVE/src" > "$WORK/flow-entry.port" 2> "$WORK/flow-entry.port.err" || exit 1
"$WORK/body-oracle$EXE" --bare "$FLOW" > "$WORK/flow-body.host" 2> "$WORK/flow-body.host.err" || exit 1
"$WORK/body-port$EXE" $IYI_TYPED_DEFINES "$FLOW" "$REPO_NATIVE/src" > "$WORK/flow-body.port" 2> "$WORK/flow-body.port.err" || exit 1
sort "$WORK/flow-entry.host" > "$WORK/flow-entry.host.sorted"
sort "$WORK/flow-entry.port" > "$WORK/flow-entry.port.sorted"
sort "$WORK/flow-body.host" > "$WORK/flow-body.host.sorted"
sort "$WORK/flow-body.port" > "$WORK/flow-body.port.sorted"
if [ ! -s "$WORK/flow-body.host.sorted" ] || ! diff -u "$WORK/flow-entry.host.sorted" "$WORK/flow-entry.port.sorted" || \
   ! diff -u "$WORK/flow-body.host.sorted" "$WORK/flow-body.port.sorted"; then
  echo 'FAIL: flow fixture differs from hosted typed nodes'
  status=1
else
  echo "  flow fixture: $(wc -l < "$WORK/flow-entry.host.sorted" | tr -d ' ') entry and $(wc -l < "$WORK/flow-body.host.sorted" | tr -d ' ') body nodes identical"
fi
if ! awk 'index($0,"check_nested(") && / Or \(Bool \| Item\)$/ {n++} END {exit n != 2}' "$WORK/flow-body.host"; then
  echo 'FAIL: hosted nested condition did not type both Or nodes as (Bool | Item)'
  status=1
fi
# Multiple assignments have their own file: the port formatter refuses them,
# and the flow fixture is held to formatter parity.
MULTI="$REPO_NATIVE/bench/fixtures/typed_bodies_flow_multi_assign.iyi"
"$WORK/entry-oracle$EXE" --bare "$MULTI" > "$WORK/multi-entry.host" 2> "$WORK/multi-entry.host.err" || exit 1
"$WORK/entry-port$EXE" $IYI_TYPED_DEFINES "$MULTI" "$REPO_NATIVE/src" > "$WORK/multi-entry.port" 2> "$WORK/multi-entry.port.err" || exit 1
"$WORK/body-oracle$EXE" --bare "$MULTI" > "$WORK/multi-body.host" 2> "$WORK/multi-body.host.err" || exit 1
"$WORK/body-port$EXE" $IYI_TYPED_DEFINES "$MULTI" "$REPO_NATIVE/src" > "$WORK/multi-body.port" 2> "$WORK/multi-body.port.err" || exit 1
sort "$WORK/multi-entry.host" > "$WORK/multi-entry.host.sorted"
sort "$WORK/multi-entry.port" > "$WORK/multi-entry.port.sorted"
sort "$WORK/multi-body.host" > "$WORK/multi-body.host.sorted"
sort "$WORK/multi-body.port" > "$WORK/multi-body.port.sorted"
if [ ! -s "$WORK/multi-body.host.sorted" ] || ! diff -u "$WORK/multi-entry.host.sorted" "$WORK/multi-entry.port.sorted" || \
   ! diff -u "$WORK/multi-body.host.sorted" "$WORK/multi-body.port.sorted"; then
  echo 'FAIL: multiple-assignment fixture differs from hosted typed nodes'
  status=1
else
  echo "  multiple-assignment fixture: $(wc -l < "$WORK/multi-entry.host.sorted" | tr -d ' ') entry and $(wc -l < "$WORK/multi-body.host.sorted" | tr -d ' ') body nodes identical"
fi
if ! awk '/ MultiAssign / {n++} END {exit n != 7}' "$WORK/multi-body.host"; then
  echo 'FAIL: hosted did not type the seven multiple assignments of the fixture'
  status=1
fi
"$WORK/types-oracle$EXE" "$MERGE" > "$WORK/merge.host" 2> "$WORK/merge.host.err" || exit 1
"$WORK/types-port$EXE" "$MERGE" > "$WORK/merge.port" 2> "$WORK/merge.port.err" || exit 1
if [ ! -s "$WORK/merge.host" ] || ! diff -u "$WORK/merge.host" "$WORK/merge.port"; then
  echo 'FAIL: union operations differ from hosted'
  status=1
else
  echo "  union fixture: $(wc -l < "$WORK/merge.host" | tr -d ' ') operations identical"
  awk '/^merge\(Union\(Int32, String\), Nil\)/ {print "  " $0}' "$WORK/merge.host"
fi

# A mutation is caught only by a successfully built and executed mutant which
# loses the specified hosted node, not by a compiler error or an unrelated diff.
check_body_mutation() {
  local owner="$1" expected="$2"
  if ! build_port bench/fixtures/typed_bodies_dump.iyi mutant-body; then
    echo 'INVALID MUTANT: body driver failed to build'
    return 2
  fi
  if ! "$WORK/mutant-body$EXE" $IYI_TYPED_DEFINES "$FLOW" "$REPO_NATIVE/src" > "$WORK/mutant.body" 2> "$WORK/mutant.body.err"; then
    echo 'INVALID MUTANT: body driver failed to run'
    return 2
  fi
  sort "$WORK/mutant.body" > "$WORK/mutant.body.sorted"
  comm -23 "$WORK/flow-body.host.sorted" "$WORK/mutant.body.sorted" > "$WORK/mutant.missing"
  if awk -v owner="$owner" -v expected="$expected" \
      'index($0, owner) && index($0, expected) {print "decisive: missing " $0; found=1; exit} END {exit !found}' "$WORK/mutant.missing"; then
    return 1
  fi
  echo "no targeted body mismatch for $owner $expected"
  return 0
}
check_type_mutation() {
  if ! build_port bench/selfhost_semantic_types_exercise.iyi mutant-types; then
    echo 'INVALID MUTANT: type query driver failed to build'
    return 2
  fi
  if ! "$WORK/mutant-types$EXE" "$MERGE" > "$WORK/mutant.types" 2> "$WORK/mutant.types.err"; then
    echo 'INVALID MUTANT: type query driver failed to run'
    return 2
  fi
  if awk -F ' => ' '$1 == "merge(Union(Int32, String), Nil)" && $2 != "(Int32 | String | Nil)" {print "decisive: " $0; found=1} END {exit !found}' "$WORK/mutant.types"; then
    return 1
  fi
  echo 'no targeted union-instantiation mismatch'
  return 0
}

# Change exactly one measured field in a temporary copy and run the same
# comparison as the corpus. Exit 1 and its directional label are both required.
prove_floor_mutation() {
  local column="$1" delta="$2" expected="$3" label="$4" rc=0
  if [ -z "$proof_name" ]; then
    echo "    FAIL: no fixture has four positive counts for $label"
    return 1
  fi
  if ! check_floor "$FLOOR" "$proof_name" "$proof_rn" "$proof_rm" "$proof_bn" "$proof_bm" > "$WORK/floor-base"; then
    echo "    FAIL: baseline floor does not match for $label"
    return 1
  fi
  if ! awk -F '\t' -v key="$proof_key" -v col="$column" -v delta="$delta" '
      BEGIN {OFS="\t"}
      $1 == key {$col += delta; changed++}
      {print}
      END {if (changed != 1) exit 2}
    ' "$FLOOR" > "$WORK/mutated.floor"; then
    echo "    FAIL: floor mutation did not change exactly one row for $label"
    return 1
  fi
  check_floor "$WORK/mutated.floor" "$proof_name" "$proof_rn" "$proof_rm" "$proof_bn" "$proof_bm" > "$WORK/floor-proof" || rc=$?
  if [ "$rc" -eq 1 ] && awk -v expected="$expected: $proof_name" 'index($0, expected) {found=1} END {exit !found}' "$WORK/floor-proof"; then
    echo "    caught: $label"
    awk 'NR == 1 {sub(/^  /, ""); print "      decisive: " $0}' "$WORK/floor-proof"
    return 0
  fi
  echo "    FAIL: $label returned $rc without $expected"
  awk '{print "      " $0}' "$WORK/floor-proof"
  return 1
}

echo
echo '== 4. Mutation proofs on every supported host'
mutations=0
caught=0
prove_mutation 'an OR condition incorrectly narrows its left operand' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        @type_filters = TypeFilters.or_filters(cond_type_filters, else_type_filters)' \
  '        @type_filters = cond_type_filters' \
  -- check_body_mutation 'check_choice(' 'Var (Item | Nil)' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'a negated condition does not invert its filter' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @type_filters = TypeFilters.invert(@type_filters)' \
  '      @type_filters = TypeFilters.invert(TypeFilters.invert(@type_filters))' \
  -- check_body_mutation 'check_negation(' 'Var Nil' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'merging a non-nil union with Nil drops Nil' \
  "$REPO/src/compiler/types/merge.iyi" \
  '    if second.nil_type? && first.is_a?(UnionType) && union_includes?(first.as(UnionType), second)' \
  '    if second.nil_type? && first.is_a?(UnionType)' \
  -- check_body_mutation 'check_merge(' 'If (Int32 | String | Nil)' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'revert lazy logical expansion and lose nested OR types' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if node.is_a?(Or)
        tree = @literal_expander.placed(@literal_expander.expand_or(node.as(Or)), node)
      elsif node.is_a?(And)
        tree = @literal_expander.placed(@literal_expander.expand_and(node.as(And)), node)
      else
        # A nested exhaustive `case` stays a `Case` here, so that its own visit types its
        # subject and checks it, as hosted visits it (main_visitor.cr:3760-3779).
        @literal_expander.root = node
        tree = node.transform(@literal_expander)
        @literal_expander.root = nil
      end' \
  '      @literal_expander.root = node
      tree = node.transform(@literal_expander)
      @literal_expander.root = nil' \
  -- check_body_mutation 'check_nested(' 'Or (Bool | Item)' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'an assignment that has no type keeps the type the local had' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '  def leave_untyped_local(name : String, value : ASTNode) : Nil
    @vars.delete(name)' \
  '  def leave_untyped_local(name : String, value : ASTNode) : Nil' \
  -- check_body_mutation 'check_dead_arm(' 'Var Leaf' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'an assignment that has no type in the then branch makes the merged local nilable' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif then_unreachable || then_untyped.has_key?(name)' \
  '        elsif then_unreachable' \
  -- check_body_mutation 'check_dead_then(' 'Var Item' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'an assignment that has no type in the else branch makes the merged local nilable' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif else_unreachable || else_untyped.has_key?(name)' \
  '        elsif else_unreachable' \
  -- check_body_mutation 'check_dead_else(' 'Var Leaf' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'an assignment of another local that has no type keeps this one from becoming nilable' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif else_unreachable || else_untyped.has_key?(name)' \
  '        elsif else_unreachable || !else_untyped.empty?' \
  -- check_body_mutation 'check_dead_other(' 'Var (Leaf | Nil)' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'a local whose assignment in a loop has no type is gone after the loop' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif bcv
          after_while[name] = bcv
        elsif wv' \
  '        elsif wv' \
  -- check_body_mutation 'check_dead_loop(' 'Var Nil' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
prove_mutation 'revert Union generic instantiation to an ordinary class instance' \
  "$REPO/src/compiler/types/type_system.iyi" \
  '    if generic_type == @program.types["Union"]?' \
  '    if false && generic_type == @program.types["Union"]?' \
  -- check_type_mutation && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
# lookup_arm_levels tells CallMatch.attempt the block was checked, so this line is the only block test on a call arm.
prove_mutation 'a call arm takes a def that yields for a call without a block' \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        next unless CallMatch.yields?(definition) == !call_node.block.nil?' \
  '        next unless true' \
  -- check_body_mutation 'check_block_arm(' 'Call Int32' && caught=$((caught + 1)) || status=1
mutations=$((mutations + 1))
for field in entry-oracle entry-matched body-oracle body-matched; do
  case "$field" in
    entry-oracle) column=3 ;;
    entry-matched) column=4 ;;
    body-oracle) column=5 ;;
    body-matched) column=6 ;;
  esac
  prove_floor_mutation "$column" -1 'RAISE THE FLOOR' "$field floor lowered" && caught=$((caught + 1)) || status=1
  mutations=$((mutations + 1))
  prove_floor_mutation "$column" 1 'BELOW FLOOR' "$field floor raised" && caught=$((caught + 1)) || status=1
  mutations=$((mutations + 1))
done
echo "  mutations: $caught/$mutations caught"
[ "$mutations" -eq 19 ] && [ "$caught" -eq 19 ] || status=1

echo
if [ "$status" -eq 0 ]; then
  echo '== ALL TYPED BODY CHECKS PASSED'
else
  echo '== SOME TYPED BODY CHECKS FAILED'
fi
exit "$status"

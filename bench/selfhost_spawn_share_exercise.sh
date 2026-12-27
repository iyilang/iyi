#!/usr/bin/env bash
export MUTATION_SKIP=1 # THROWAWAY
# Compare hosted placement notes with the native non-Share witness sidecar.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo 'a functional Python interpreter is required' >&2; exit 1; fi
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
REPO_NATIVE="$(native_path "$REPO")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
. "$REPO/bench/lib/mutation.sh"
corpus="$REPO/bench/fixtures/spawnshare_corpus.iyi"
branch="$REPO/bench/fixtures/spawnshare_dead_branch.iyi"
process="$REPO/bench/fixtures/spawnshare_process.iyi"
names="$REPO/bench/fixtures/spawnshare_names.iyi"
reach="$REPO/bench/fixtures/spawnshare_reach.iyi"
cleanup="$REPO/bench/fixtures/spawnshare_cleanup.iyi"

run_monitored() {
  if [ -n "${IYI_MEMORY_MONITOR:-}" ]; then
    "$IYI_MEMORY_MONITOR" "$@"
  else
    "$@"
  fi
}

native_probe() {
  local compiler="$1" source="$2" output="$3"
  run_monitored "$compiler" "$(native_path "$source")" -o "$(native_path "$output")" --pipeline typed --prelude --probe-phase --keep-going
}

build_compiler() {
  run_monitored "$IYI" build -o "$(native_path "$1")" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$2" 2>&1
}

compare_sites() {
  "$PY" - "$(native_path "$1")" "$(native_path "$2")" "$(native_path "$3")" "$4" <<'PY'
import pathlib, re, sys
source, hosted_path, native_path, kind = map(pathlib.Path, sys.argv[1:])
kind = str(kind)
lines = source.read_text().splitlines()
sites = {}
for number, line in enumerate(lines, 1):
    # Outside std, any group method whose name starts with `spawn` is a site
    # to compare: one that is not `spawn` must be `none` on both sides.
    if re.search(r'\bg\.spawn\b' if kind == 'process' else r'\bg\.spawn', line):
        if kind in ('corpus', 'branch', 'names', 'reach', 'cleanup'):
            # `gap: why` is a site the port leaves unproven (refused) where hosted gave a verdict: the NEEDS list.
            # *why* is words of the native reason, so the site is unproven for the cause the list names.
            # `port: stays` is a race hosted does not see: it runs the spawn in parallel, the port keeps it in its unit.
            match = re.search(r'# hosted: (stays|parallel|own|unit|none)(?:; gap: ([^;]+))?(?:; port: (stays))?', line)
            if not match:
                raise SystemExit(f'FAIL {source.name}:{number}: missing hosted annotation')
            sites[number] = (match.group(1), (match.group(2) or '').strip(), match.group(3))
        else:
            sites[number] = ('stays', '', None)
if not sites:
    raise SystemExit(f'FAIL {source}: no spawn sites found')
notes = {}
for line in hosted_path.read_text().splitlines():
    match = re.match(r'^(.*):(\d+):(\d+): note: spawn (.*)$', line)
    if (match and pathlib.Path(match.group(1)).name == source.name and
            match.group(4).startswith(("stays in its spawner's unit", 'runs in parallel',
                                       'runs in a unit of its own', 'runs in the Unit'))):
        notes.setdefault(int(match.group(2)), []).append(match.group(4))
verdicts = {}
for line in native_path.read_text().splitlines():
    cols = line.split('\t')
    if len(cols) < 5 or cols[0] != 'spawn':
        continue
    match = re.match(r'^(.*):(\d+):(\d+)$', cols[1])
    if match and pathlib.Path(match.group(1)).name == source.name:
        verdicts.setdefault(int(match.group(2)), []).append((cols[2], cols[4]))
for number, (expected, gap, alone) in sites.items():
    host = notes.get(number, [])
    native = verdicts.get(number, [])
    if expected == 'none':
        if host or native:
            raise SystemExit(f'FAIL {source.name}:{number}: a spawn was recorded where there is none: {host!r} {native!r}')
        print(f'{source.name}:{number}: hosted=none native=none')
        continue
    if not host or not native:
        raise SystemExit(f'FAIL {source.name}:{number}: missing hosted note or native verdict: {host!r} {native!r}')
    if expected == 'stays':
        if not all(note.startswith("stays in its spawner's unit") for note in host):
            raise SystemExit(f'FAIL {source.name}:{number}: hosted did not stay: {host!r}')
    elif expected == 'own':
        if not all(note.startswith('runs in a unit of its own') for note in host):
            raise SystemExit(f'FAIL {source.name}:{number}: hosted did not give it a unit of its own: {host!r}')
    elif expected == 'unit':
        if not all(note.startswith('runs in the Unit') for note in host):
            raise SystemExit(f'FAIL {source.name}:{number}: hosted did not run it in the Unit: {host!r}')
    elif not all(note.startswith('runs in parallel') for note in host):
        raise SystemExit(f'FAIL {source.name}:{number}: hosted did not run in parallel: {host!r}')
    # A plain spawn hosted runs in parallel is pooled, one asking for `unit: :new` too; one hosted keeps is kept
    # as written. A verdict the port cannot reach exactly is unproven, a refusal, and only where `gap:` says so.
    wanted = 'unproven' if gap else 'as-written' if alone else {'own': 'pooled', 'parallel': 'pooled', 'stays': 'as-written', 'unit': 'as-written'}.get(expected)
    if wanted is None:
        raise SystemExit(f'FAIL {source.name}:{number}: hosted={expected} has no native placement; mark the site with `; gap: why`')
    for placement, reason in native:
        if placement != wanted:
            raise SystemExit(f'FAIL {source.name}:{number}: native {placement}, expected {wanted}: {reason}')
        if gap and gap not in reason:
            raise SystemExit(f'FAIL {source.name}:{number}: unproven for another cause than `{gap}`: {reason}')
        if wanted == 'as-written' and not alone:
            without_module = [re.sub(r' \(module `[^`]+`\)', '', note) for note in host]
            if not any(reason in note for note in without_module):
                raise SystemExit(f'FAIL {source.name}:{number}: native reason absent from hosted: {reason!r}, {host!r}')
            if kind == 'process' and 'the block captures `child : ' not in reason:
                raise SystemExit(f'FAIL {source.name}:{number}: expected child capture: {reason}')
    print(f'{source.name}:{number}: hosted={expected} native={wanted}' + (' (gap)' if gap else ' (the port alone)' if alone else ''))
PY
}

check_fixture() {
  local fixture="$1" source="$2" label="$3"
  if ! run_monitored "$IYI" check --explain-spawn-std "$(native_path "$fixture")" > "$WORK/$label.hosted" 2>&1; then
    echo "FAIL: hosted check ($label)"; cat "$WORK/$label.hosted"; return 1
  fi
  native_probe "$WORK/compiler$EXE" "$fixture" "$WORK/$label" > "$WORK/$label.native" 2>&1
  local rc=$?
  if [ "$rc" -gt 1 ]; then
    echo "FAIL: native probe crashed ($label, exit $rc)"
    cat "$WORK/$label.native"
    return 1
  fi
  # The keep-going compiler may refuse later lowering, but a completed table
  # writes both sidecars. A stream left by an interrupted run is not a table.
  if [ ! -f "$WORK/$label.names" ] || [ ! -f "$WORK/$label.refusals" ]; then
    echo "FAIL: native probe did not finish its sidecar ($label, exit $rc)"
    tail -n 30 "$WORK/$label.native"
    return 1
  fi
  if ! compare_sites "$source" "$WORK/$label.hosted" "$WORK/$label.refusals" "$label"; then
    echo "Hosted notes ($label):"; grep -F ': note: spawn ' "$WORK/$label.hosted" || :
    echo "Native spawn verdicts ($label):"; grep '^spawn' "$WORK/$label.refusals" || :
    return 1
  fi
}

# The sidecar's pool row is the site the pool reach walk actually stops at.
reach_is() {
  "$PY" - "$(native_path "$branch")" "$(native_path "$1")" "$2" <<'PY'
import pathlib, re, sys
source, sidecar = map(pathlib.Path, sys.argv[1:3])
label = sys.argv[3]
sites = [i for i, line in enumerate(source.read_text().splitlines(), 1)
         if re.search(r'; site: ' + re.escape(label) + r'\s*$', line)]
if len(sites) != 1:
    raise SystemExit(f'FAIL: expected one fixture site for {label}, got {sites}')
reached = []
for line in sidecar.read_text().splitlines():
    cols = line.split('\t')
    if len(cols) == 3 and cols[0] == 'pool':
        reached.append(cols[1])
if len(reached) != 1:
    raise SystemExit(f'FAIL: expected one pool row, got {reached!r}')
match = re.match(r'^(.*):(\d+):(\d+)(?: in .*)?$', reached[0])
if not match or pathlib.Path(match.group(1)).name != source.name or int(match.group(2)) != sites[0]:
    raise SystemExit(f'FAIL: expected reached site {label} at {source.name}:{sites[0]}, got {reached[0]}')
print(f'pool reach: {label} at {source.name}:{sites[0]}')
PY
}

if ! build_compiler "$WORK/compiler$EXE" "$WORK/compiler.log"; then
  echo 'FAIL: native compiler tool did not build'; cat "$WORK/compiler.log"; exit 1
fi
check_fixture "$corpus" "$corpus" corpus || exit 1
check_fixture "$branch" "$branch" branch || exit 1
reach_is "$WORK/branch.refusals" live_else || exit 1
check_fixture "$reach" "$reach" reach || exit 1
check_fixture "$cleanup" "$cleanup" cleanup || exit 1

# A broken compiler build or interrupted probe is invalid, not a caught mutant.
# The check returns nonzero only after the mutant compiled and the exact Assign
# site's placement changed from the already-checked as-written to pooled.
check_assign_mutation() {
  if ! build_compiler "$WORK/mutant$EXE" "$WORK/mutant.build"; then
    echo 'INVALID: mutant compiler did not build'; cat "$WORK/mutant.build"; return 2
  fi
  local rc=0
  native_probe "$WORK/mutant$EXE" "$corpus" "$WORK/mutant-result" > "$WORK/mutant.log" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] || [ ! -f "$WORK/mutant-result.names" ] || [ ! -f "$WORK/mutant-result.refusals" ]; then
    echo 'INVALID: mutant crashed or did not produce a complete sidecar'; tail -n 30 "$WORK/mutant.log"; return 2
  fi
  if "$PY" - "$(native_path "$corpus")" "$(native_path "$WORK/mutant-result.refusals")" <<'PY'
import pathlib, re, sys
source, refusals = map(pathlib.Path, sys.argv[1:])
lines = source.read_text().splitlines()
sites = [i for i, line in enumerate(lines, 1) if 'g.spawn { assigned.n }' in line]
if len(sites) != 1:
    raise SystemExit(1)
found = []
for line in refusals.read_text().splitlines():
    cols = line.split('\t')
    if len(cols) < 5 or cols[0] != 'spawn':
        continue
    match = re.match(r'^(.*):(\d+):(\d+)$', cols[1])
    if match and pathlib.Path(match.group(1)).name == source.name and int(match.group(2)) == sites[0]:
        found.append(cols[2])
if not found or any(item != 'pooled' for item in found):
    raise SystemExit(1)
print('mutant compiled and pooled the Assign site')
PY
  then
    return 1
  fi
  echo 'INVALID: mutant did not change the Assign site as expected'
  return 0
}
prove_mutation 'instance assignment witness removed' "$REPO/src/compiler/semantic/share.iyi" \
  '    note(node.target)' '    # assignment witness deliberately omitted' -- check_assign_mutation || exit 1

# One placement proof's mutation: caught only if the compiler builds, the
# sidecar completes, and every spawn row on the line marked `site: <site>` in
# the fixture (the reach fixture unless a fourth argument names one) moved to
# <placement>; `unproven:words` also wants *words* in the row's reason.
check_site_mutation() {
  local site="$1" placement="$2" tag="$3" source="${4:-$reach}"
  if ! build_compiler "$WORK/$tag-compiler$EXE" "$WORK/$tag.build"; then
    echo "INVALID: $tag compiler did not build"; cat "$WORK/$tag.build"; return 2
  fi
  local rc=0
  native_probe "$WORK/$tag-compiler$EXE" "$source" "$WORK/$tag" > "$WORK/$tag.log" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] || [ ! -f "$WORK/$tag.names" ] || [ ! -f "$WORK/$tag.refusals" ]; then
    echo "INVALID: $tag crashed or did not produce a complete sidecar"; tail -n 30 "$WORK/$tag.log"; return 2
  fi
  if "$PY" - "$(native_path "$source")" "$(native_path "$WORK/$tag.refusals")" "$site" "$placement" <<'PY'
import pathlib, re, sys
source, refusals = map(pathlib.Path, sys.argv[1:3])
site, placement = sys.argv[3:5]
placement, _, words = placement.partition(':')
lines = [i for i, line in enumerate(source.read_text().splitlines(), 1) if re.search(r'; site: ' + re.escape(site) + r'\s*$', line)]
if len(lines) != 1:
    raise SystemExit(1)
found = []
for line in refusals.read_text().splitlines():
    cols = line.split('\t')
    if len(cols) < 5 or cols[0] != 'spawn':
        continue
    match = re.match(r'^(.*):(\d+):(\d+)$', cols[1])
    if match and pathlib.Path(match.group(1)).name == source.name and int(match.group(2)) == lines[0]:
        found.append((cols[2], cols[4]))
if not found or any(item != placement or words not in reason for item, reason in found):
    print(f'{site}: {found!r}, predicted {placement}')
    raise SystemExit(1)
print(f'mutant compiled and moved {site} to {placement}')
PY
  then
    return 1
  fi
  echo "INVALID: $tag did not move $site to $placement"
  return 0
}
prove_mutation 'constants the block names go unasked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    walk.constants.each do |constant|' '    ([] of SpawnConstant).each do |constant|' -- check_site_mutation named_constant pooled m-const || exit 1
prove_mutation 'a class variable written after its initializer reads as unwritten' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      if where = @reach.written(cvar.object_id)' '      if where = (false ? @reach.written(cvar.object_id) : nil)' -- check_site_mutation class_var_written pooled m-cvar || exit 1
prove_mutation 'a receiverless call of a self method captures nothing' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    capture_self if receiverless_self?(node)' '    nil' -- check_site_mutation receiverless_self pooled m-self || exit 1
prove_mutation "a macro of the type does not answer the program's own call of its name" "$REPO/src/compiler/semantic/share.iyi" \
  '        asked = node.global ?' '        asked = false ?' -- check_site_mutation normalized_raise pooled m-global || exit 1
prove_mutation 'the reach walk follows no call' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '      @calls << target if @defs.add(target.node_id)' '      @defs.add(target.node_id)' -- check_site_mutation reached_constant pooled m-calls || exit 1
# A claim is the proof's to hold or to refuse (ReachProof, bench/selfhost_error_text_exercise.sh): the state it covers keeps
# no spawn in its spawner's unit.
prove_mutation 'claimed state keeps a spawn in its unit' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      next if named.claim
      proof = @share.proof(named.type)' '      proof = @share.proof(named.type)' -- check_site_mutation safe_reach as-written m-claim || exit 1
# A claim that covers state it was not written on: the spawn hosted keeps would run in parallel.
prove_mutation 'a claim outlives the declaration it precedes' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if node.is_a?(Expressions) || node.is_a?(Annotation) || node.is_a?(Nop)' \
  '    return if node.is_a?(Expressions) || node.is_a?(Annotation) || node.is_a?(Nop) || node.is_a?(Assign)' -- check_site_mutation stale_claim pooled m-stale || exit 1
# The declaration pass reads a class variable's value too (`@@a = [0]`'s elements), and a nested node drops a claim
# as any statement does, so the mutant keeps the claim past the declaration and the nodes inside it.
prove_mutation 'a class variable claim outlives the declaration it precedes' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if node.is_a?(Expressions) || node.is_a?(Annotation) || node.is_a?(Nop)' \
  '    return if node.is_a?(Expressions) || node.is_a?(Annotation) || node.is_a?(Nop) || node.is_a?(Assign) || @exp_nest > 0' -- check_site_mutation class_var_claim pooled m-stale-cvar || exit 1
prove_mutation 'a claim outlives a statement that is not a declaration' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if node.is_a?(Call) && node.as(Call).expanded' \
  '    return if node.is_a?(Call) || @exp_nest > 0' -- check_site_mutation claim_dropped pooled m-claim-call || exit 1
prove_mutation 'a claim is dropped by a call a macro expanded' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if node.is_a?(Call) && node.as(Call).expanded' '    nil' -- check_site_mutation claim_macro_call as-written m-claim-expanded || exit 1
prove_mutation 'a claim is dropped by macro code' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if node.is_a?(MacroExpression) || node.is_a?(MacroIf) || node.is_a?(MacroFor)' '    nil' -- check_site_mutation claim_macro_if as-written m-claim-macro || exit 1
prove_mutation 'a class variable written in a class body reads as unwritten' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '        found[write.var.object_id] = "at line #{write.line}" unless found.has_key?(write.var.object_id)' '        nil' -- check_site_mutation class_body_write pooled m-root || exit 1
prove_mutation 'a splat handing on a proc is read as no hand' "$REPO/src/compiler/semantic/share_reach.iyi" \
  "          unsure(\"a splat at #{arg.location} hands on a proc, which hosted's cleaned call matches to a parameter\") if type.to_s.includes?(\"Proc(\")" \
  '          nil' -- check_site_mutation splat_proc pooled m-splat || exit 1
prove_mutation 'a proc handed to a C function reaches nothing' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '          else
            @passes << member
          end' '          else
            nil
          end' -- check_site_mutation lib_pass pooled m-lib-pass || exit 1
prove_mutation 'a class variable an is_a? folds away is a kept name' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        return if var_like?(is_a.obj) && !spawn_static_is_a(@visitor, is_a).nil?' '        nil' -- check_site_mutation tentative_class_var as-written m-tentative || exit 1
# What a macro of the captured self asks and the port cannot answer leaves the site unproven (spawn_placement.iyi, `proof.uncertain`).
# No site of the corpora does since macros have TypeNode#methods, so no broken copy shows here.
prove_mutation 'a virtual type is its base alone' "$REPO/src/compiler/semantic/share.iyi" \
  '      TypeQueries.all_subclasses(base).each do |subclass|' '      ([] of Type).each do |subclass|' -- check_site_mutation virtual_self pooled m-virtual || exit 1
prove_mutation 'a class variable written in a proc literal reads as unwritten' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '    @in_proc += 1
    node.def.body.accept(self)' '    @in_proc += 1' -- check_site_mutation class_var_proc_write pooled m-cvar-proc || exit 1
prove_mutation 'an is_a? its operand always passes is left to the value' "$REPO/src/compiler/types/indirection.iyi" \
  '      decided = true' '      decided = nil' -- check_site_mutation isa_fold_class_var as-written m-isa-cvar || exit 1
prove_mutation 'a lib argument converted by to_unsafe reaches nothing' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '      unsure("a lib call at #{node.location} converts an argument by its to_unsafe method, which the port does not type")' '      nil' -- check_site_mutation lib_to_unsafe pooled m-to-unsafe || exit 1
prove_mutation 'a literal a defer node holds is an ordinary argument' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '        deferred = owner.as(MetaclassType).instance_type.to_s == "IyiDeferNode" && !@reach.prelude_at?(@home)' '        deferred = false' -- check_site_mutation defer_literal pooled m-defer || exit 1
prove_mutation 'a def calling its own proc parameter reaches every literal of its type' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '    if name = own_param(node.obj)' '    if name = own_param(nil)' -- check_site_mutation own_param_call as-written m-param || exit 1
prove_mutation 'an is_a? its operand never passes is left to the value' "$REPO/src/compiler/types/indirection.iyi" \
  '      decided = false' '      decided = nil' -- check_site_mutation isa_fold as-written m-isa || exit 1
# Macro code is read as what it expands to on the type (share.iyi MutationScanner): its sites and the macros it calls,
# and, where it needs more than the type (a `forall` variable it reads), in the instances the typer kept.
prove_mutation 'a macro control site is not read' "$REPO/src/compiler/semantic/share.iyi" \
  '  def read_site(node : ASTNode) : Nil
' '  def read_site(node : ASTNode) : Nil
    return
' -- check_site_mutation for_constant pooled m-site-unread || exit 1
prove_mutation 'a macro a call names is not read' "$REPO/src/compiler/semantic/share.iyi" \
  '          read_call(the_macro, node, scope.as(ModuleType))' '          nil' -- check_site_mutation ivar_bare pooled m-call-unread || exit 1
prove_mutation 'a macro called inside the text of a site is not read' "$REPO/src/compiler/semantic/share.iyi" \
  '    @nesting += 1
    result.accept(self)' '    @nesting += 1' -- check_site_mutation macro_if_macro_call pooled m-expansion-unread || exit 1
prove_mutation 'the instances the typer kept are not read' "$REPO/src/compiler/semantic/share.iyi" \
  '            if scanner.unexpanded
' '            if false && scanner.unexpanded
' -- check_site_mutation forall_write pooled m-no-instances || exit 1
prove_mutation 'an instance a block was given to is read as kept by the type' "$REPO/src/compiler/semantic/share.iyi" \
  '                next unless instance.kept_by_type' '                nil' -- check_site_mutation forall_block as-written m-kept || exit 1
prove_mutation 'an instance of another type is read' "$REPO/src/compiler/semantic/share.iyi" \
  '                next unless (self_type = instance.self_type) && self_type.devirtualize.object_id == type.object_id' '                next unless instance.self_type' -- check_site_mutation forall_other_type as-written m-other-type || exit 1
prove_mutation 'a site the typer expanded is expanded again' "$REPO/src/compiler/semantic/share.iyi" \
  '    if expanded = @expansions[node]?' '    if expanded = (false ? @expansions[node]? : nil)' -- check_site_mutation forall_nested pooled m-expansions || exit 1
prove_mutation 'an expansion that failed with no variable to blame is read as expanded' "$REPO/src/compiler/semantic/share.iyi" \
  '    @unsure = true unless (free = @definition.free_vars) && !free.empty?' '    nil' -- check_site_mutation cut_splice pooled m-unsure || exit 1
prove_mutation 'an expansion that failed in a forall def is unsure' "$REPO/src/compiler/semantic/share.iyi" \
  '    @unsure = true unless (free = @definition.free_vars) && !free.empty?' '    @unsure = true' -- check_site_mutation forall_uncalled 'unproven:holds macro code' m-unsure-forall || exit 1
prove_mutation 'a site names no def for @def' "$REPO/src/compiler/semantic/inline_macros.iyi" \
  'normalizer.program_facts, false, in_def)
  first = report.sites.first
  if f = report.failure
    return f' 'normalizer.program_facts, false)
  first = report.sites.first
  if f = report.failure
    return f' -- check_site_mutation names_args 'unproven:holds macro code' m-site-def || exit 1
prove_mutation 'a macro call names no def for @def' "$REPO/src/compiler/macros/engine.iyi" \
  '    rep = report(a_macro, call, path_lookup, scope_name, facts, macro_def, bindings)' '    rep = report(a_macro, call, path_lookup, scope_name, facts, nil, bindings)' -- check_site_mutation names_call_args 'unproven:holds macro code' m-call-def || exit 1
prove_mutation "an Arg's name is its inside spelling" "$REPO/src/compiler/macros/nodes.iyi" \
  '      when "name"          then MacroId.new(node.external_name)' '      when "name"          then MacroId.new(node.name)' -- check_site_mutation ext_arg_name pooled m-arg-name || exit 1
prove_mutation "an Arg's internal_name is its outside spelling" "$REPO/src/compiler/macros/nodes.iyi" \
  '      when "internal_name" then MacroId.new(node.name)' '      when "internal_name" then MacroId.new(node.external_name)' -- check_site_mutation internal_arg_name as-written m-arg-internal || exit 1
# `@def` is the def as written (hosted `@untyped_def`), not the typed instance a call rewrote, and what it and its Args
# print as.
prove_mutation '@def is the typed instance in a body' "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return current.origin || current' '      return current' -- check_site_mutation def_default pooled m-def-instance || exit 1
prove_mutation 'an Arg prints its outside spelling even when it is its name' "$REPO/src/compiler/syntax/ast.iyi" \
  '    if @external_name != @name' '    if true' -- check_site_mutation def_prints pooled m-arg-print || exit 1
prove_mutation 'no free variables is an empty list that prints bare' "$REPO/src/compiler/macros/nodes.iyi" \
  '    return ArrayLiteral.new([] of ASTNode, Path.global("NoReturn")) if written.nil? || written.empty?' '    return ArrayLiteral.new([] of ASTNode) if written.nil? || written.empty?' -- check_site_mutation def_free_vars pooled m-free-vars || exit 1
prove_mutation 'a def that yields accepts no block' "$REPO/src/compiler/macros/methods.iyi" \
  '        return BoolLiteral.new(MacroMethods.accepts_block?(def_node))' '        return BoolLiteral.new(false)' -- check_site_mutation def_accepts_block pooled m-accepts-block || exit 1
# The cleaned block's shapes (spawnshare_cleanup): a captured local assigned again (check_thread_capture_assigned_once),
# an if the cleanup folds or keeps whole, and what a literal's expansion names.
SP="$REPO/src/compiler/semantic/spawn_placement.iyi"
prove_mutation 'a captured local the block assigns reads as assigned once' "$SP" \
  '    unless inside.assigns.empty?' '    unless true' -- check_site_mutation assign_inside pooled m-assign-inside "$cleanup" || exit 1
prove_mutation 'an assignment after the spawn reads as one before it' "$SP" \
  '      elsif assign.after' '      elsif false' -- check_site_mutation assign_after pooled m-assign-after "$cleanup" || exit 1
prove_mutation 'a loop around the spawn holds no assignment' "$SP" \
  '      if assign.regions.any? { |region| outside.start_regions.any? { |held| held.node_id == region.node_id } }' \
  '      if false' -- check_site_mutation assign_loop pooled m-assign-loop "$cleanup" || exit 1
prove_mutation 'a proc assigning the capture runs before the spawn' "$SP" \
  '      elsif assign.regions.any? { |region| region.is_a?(ProcLiteral) || (region.is_a?(Block) && !region.as(Block).fun_literal.nil?) }' \
  '      elsif false' -- check_site_mutation assign_proc pooled m-assign-proc "$cleanup" || exit 1
prove_mutation 'a block parameter of the same name is the capture' "$SP" \
  '    return unless found.as(ClosureBinding).object_id == @binding.object_id' '    nil' -- check_site_mutation assign_shadowed as-written m-assign-shadow "$cleanup" || exit 1
prove_mutation "a def's scope is not walked for the capture's assignments" "$SP" \
  '    if node.is_a?(Def)
      body = node.as(Def).body' '    if false
      body = node.as(Def).body' -- check_site_mutation assign_def 'as-written:which is assigned again after the capture' m-assign-def "$cleanup" || exit 1
prove_mutation 'an if hosted keeps whole reads as one it may fold' "$SP" \
  '        if status == 0' '        if false' -- check_site_mutation fold_none 'unproven:may fold' m-fold-none "$cleanup" || exit 1
prove_mutation "a folded if's dead branch is not walked" "$SP" \
  '          walk(branch.then)
          walk_untransformed(branch.else)' '          walk(branch.then)' -- check_site_mutation fold_dead_capture pooled m-fold-dead "$cleanup" || exit 1
prove_mutation "an is_a? in a folded if's dead branch folds too" "$SP" \
  '      unless @untransformed
        unless @visitor.type_of?(is_a.obj) && @visitor.type_of?(is_a.const)' '      if true
        unless @visitor.type_of?(is_a.obj) && @visitor.type_of?(is_a.const)' -- check_site_mutation fold_dead_class_var pooled m-fold-cvar "$cleanup" || exit 1
prove_mutation 'a nil condition folds to its then branch' "$SP" \
  '  type.is_a?(NilType) ? -1 : 0' '  type.is_a?(NilType) ? 1 : 0' -- check_site_mutation fold_nil pooled m-fold-nil "$cleanup" || exit 1
prove_mutation 'a local named only in a typeof is closed over' "$REPO/src/compiler/semantic/closures.iyi" \
  '        return binding if @in_typeof' '        nil' -- check_site_mutation typeof_only as-written m-typeof "$cleanup" || exit 1
prove_mutation 'what a typeof names is not met in a block that closes over another local' "$SP" \
  '      node.as(TypeOf).expressions.each { |exp| walk(exp) }' '      nil' -- check_site_mutation typeof_beside pooled m-typeof-beside "$cleanup" || exit 1
prove_mutation "a tuple literal's elements are not walked" "$SP" \
  '      elements = node.as(TupleLiteral).elements' '      elements = [] of ASTNode' -- check_site_mutation tuple_capture pooled m-tuple "$cleanup" || exit 1
prove_mutation 'the keyword self written in a plain spawn block captures nothing' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      capture_self if @typeof_depth == 0' '      nil' -- check_site_mutation self_keyword pooled m-self-kw "$cleanup" || exit 1
prove_mutation "what an object's instance variables start with reaches nothing" "$REPO/src/compiler/semantic/share_reach.iyi" \
  '      made(node) if body.is_a?(Primitive) && body.as(Primitive).name == "allocate"' '      nil' -- check_site_mutation made_initializer pooled m-made || exit 1
prove_mutation 'a class variable of a Share type is no cell' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '    return nil if named.constant || named.claim || library_place?(named.place)' '    return nil if named.constant || true' -- check_site_mutation written_cell pooled m-cell || exit 1
prove_mutation 'a generic type written in the block is not known' "$SP" \
  '    elsif node.is_a?(Generic)' '    elsif false && node.is_a?(Generic)' -- check_site_mutation generic_path 'unproven:Generic' m-generic "$cleanup" || exit 1

# A control is caught only if its compiler builds, its sidecar completes, and
# the reported reach moves to the exact site predicted by that mutation.
check_reach_mutation() {
  local wanted="$1" tag="$2"
  if ! build_compiler "$WORK/$tag-compiler$EXE" "$WORK/$tag.build"; then
    echo "INVALID: $tag compiler did not build"; cat "$WORK/$tag.build"; return 2
  fi
  local rc=0
  native_probe "$WORK/$tag-compiler$EXE" "$branch" "$WORK/$tag" > "$WORK/$tag.log" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] || [ ! -f "$WORK/$tag.names" ] || [ ! -f "$WORK/$tag.refusals" ]; then
    echo "INVALID: $tag crashed or did not produce a complete sidecar"; tail -n 30 "$WORK/$tag.log"; return 2
  fi
  if reach_is "$WORK/$tag.refusals" "$wanted"; then
    echo "compiled $tag mutant moved reach to $wanted"
    return 1
  fi
  echo "INVALID: $tag did not move reach to $wanted"
  return 0
}

prove_mutation 'pool reach visits the Nil-dead then arm' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '  def visit(node : If) : Bool
    node.cond.accept(self)
    truth = static_truthiness(@visitor, node.cond)
    node.then.accept(self) unless truth == -1
    node.else.accept(self) unless truth == 1
    false
  end

  def visit(node : Path)' \
  '  def visit(node : If) : Bool
    node.cond.accept(self)
    truth = 0
    node.then.accept(self) unless truth == -1
    node.else.accept(self) unless truth == 1
    false
  end

  def visit(node : Path)' -- check_reach_mutation dead_then reach-dead || exit 1

prove_mutation 'pool reach drops the live else arm' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '  def visit(node : If) : Bool
    node.cond.accept(self)
    truth = static_truthiness(@visitor, node.cond)
    node.then.accept(self) unless truth == -1
    node.else.accept(self) unless truth == 1
    false
  end

  def visit(node : Path)' \
  '  def visit(node : If) : Bool
    node.cond.accept(self)
    truth = static_truthiness(@visitor, node.cond)
    node.then.accept(self) unless truth == -1
    node.else.accept(self) unless truth != 0
    false
  end

  def visit(node : Path)' -- check_reach_mutation nilable_then reach-else || exit 1

# Which calls are spawns at all. Each control is caught only if its compiler
# builds, its sidecar completes, and the lines holding a spawn row are exactly
# the fixture lines annotated with the kinds that mutation predicts.
check_fixture "$names" "$names" names || exit 1
check_names_mutation() {
  local tag="$1"; shift
  if ! build_compiler "$WORK/$tag-compiler$EXE" "$WORK/$tag.build"; then
    echo "INVALID: $tag compiler did not build"; cat "$WORK/$tag.build"; return 2
  fi
  local rc=0
  native_probe "$WORK/$tag-compiler$EXE" "$names" "$WORK/$tag" > "$WORK/$tag.log" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] || [ ! -f "$WORK/$tag.names" ] || [ ! -f "$WORK/$tag.refusals" ]; then
    echo "INVALID: $tag crashed or did not produce a complete sidecar"; tail -n 30 "$WORK/$tag.log"; return 2
  fi
  if "$PY" - "$(native_path "$names")" "$(native_path "$WORK/$tag.refusals")" "$@" <<'PY'
import pathlib, re, sys
source, refusals = map(pathlib.Path, sys.argv[1:3])
kinds = set(sys.argv[3:])
predicted = set()
for number, line in enumerate(source.read_text().splitlines(), 1):
    match = re.search(r'# hosted: (\w+)', line)
    if match and re.search(r'\bg\.spawn', line) and match.group(1) in kinds:
        predicted.add(number)
found = set()
for line in refusals.read_text().splitlines():
    cols = line.split('\t')
    if len(cols) < 5 or cols[0] != 'spawn':
        continue
    match = re.match(r'^(.*):(\d+):(\d+)$', cols[1])
    if match and pathlib.Path(match.group(1)).name == source.name:
        found.add(int(match.group(2)))
unmutated = {'parallel', 'stays', 'own', 'unit'}
if not predicted or kinds == unmutated or found != predicted:
    print(f'spawn rows on lines {sorted(found)}, predicted {sorted(predicted)}')
    raise SystemExit(1)
print(f'mutant compiled and its spawn rows are on lines {sorted(found)}')
PY
  then
    return 1
  fi
  echo "INVALID: $tag did not move the spawn rows as predicted"
  return 0
}
prove_mutation 'any group method whose name starts with spawn is a spawn' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '  name == "spawn" || name.starts_with?("spawn:")' '  name.starts_with?("spawn")' -- check_names_mutation names-prefix parallel stays own unit none || exit 1
prove_mutation 'a spawn with named parts is not a spawn' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '  name == "spawn" || name.starts_with?("spawn:")' '  name == "spawn"' -- check_names_mutation names-plain parallel || exit 1
prove_mutation 'a plain spawn is not a spawn' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '  name == "spawn" || name.starts_with?("spawn:")' '  name.starts_with?("spawn:")' -- check_names_mutation names-named stays own unit || exit 1
check_fixture "$process" "$REPO/src/std/process.iyi" process || exit 1

# The Share boundary (hosted cleanup_transformer.cr check_share_boundary, SPEC.md III.4.4): a block that crosses one
# - `g.spawn(unit: :new)`'s, `spawn(in: u)`'s, `IyiThread.start`'s, a `@[Share]` def's, an owning type's lock's - may
# capture only Share values, and the arguments a `@[Share]` def hands to other threads must be Share. Hosted refuses
# the program otherwise, so each case of the fixture is a program of its own, split at its `#=== name: expectation`
# lines: it builds, or it is refused with the words the line gives, and the native compiler must do the same, the
# words in its refusal as in hosted's.
boundary_dir="$WORK/boundary"
mkdir -p "$boundary_dir"
# run_boundary_cases COMPILER NAMES...: every case (or the named ones) through hosted, once, and through COMPILER;
# prints a line per case, exit 1 when the native side differs from the expectation, 2 when hosted does.
run_boundary_cases() {
  local compiler="$1"; shift
  IYI_GATE_BASH="$(native_path "$(command -v bash)")" \
  "$PY" - "$(native_path "$IYI")" "$(native_path "$compiler")" "$(native_path "$REPO/bench/fixtures/shareboundary_cases.fixture")" "$(native_path "$boundary_dir")" "$@" <<'PY'
import concurrent.futures, os, re, subprocess, sys
iyi, compiler, fixture, work = sys.argv[1:5]
only = set(sys.argv[5:])
parts = re.split(r'^#=== ', open(fixture).read(), flags=re.M)[1:]
common, cases = '', []
for part in parts:
    head, _, body = part.partition('\n')
    name, _, expect = head.partition(': ')
    if name == 'common':
        common = body
    else:
        cases.append((name, expect.strip(), body))
if not cases:
    raise SystemExit('FAIL: no cases in the fixture')
if len({name for name, _, _ in cases}) != len(cases):
    raise SystemExit('FAIL: a case name is used twice')
unknown = only - {name for name, _, _ in cases}
if unknown:
    raise SystemExit(f'FAIL: no such case {sorted(unknown)}')
tag = 'native-' + os.path.basename(compiler).replace('.exe', '')
# bin/iyi is a shell script: native Windows Python cannot start it, so it goes through the gate's own (Git) bash,
# named by its full path: a bare 'bash' resolves to System32's WSL launcher before PATH is searched.
hosted = [iyi] if os.name != 'nt' or iyi.lower().endswith(('.exe', '.bat', '.cmd')) else [os.environ['IYI_GATE_BASH'], iyi]
def words_of(expect):
    return expect[len('refuses '):] if expect.startswith('refuses ') else None
# `port refuses <words>`: a race hosted does not see, and builds.
def port_words_of(expect):
    return expect[len('port refuses '):] if expect.startswith('port refuses ') else None
def run(case):
    name, expect, body = case
    path = os.path.join(work, name + '.iyi')
    lines = body.split('\n')
    # A case that opens with `@[Unsafe(...)]` (the program is marked unsafe) and/or `module name` (its defs are a
    # module's) has those lines above the common section.
    head = 0
    while head < len(lines) and (lines[head].startswith('@[Unsafe(') or lines[head].startswith('module ')):
        head += 1
    text = '\n'.join(lines[:head]) + '\n' + common + '\n'.join(lines[head:])
    with open(path, 'w') as f:
        f.write(text)
    cache = os.path.join(work, name + '.hosted.txt')
    if not os.path.exists(cache):
        h = subprocess.run(hosted + ['build', '-o', os.path.join(work, name + '.hosted'), path], capture_output=True, text=True, cwd=work, timeout=900)
        with open(cache, 'w') as f:
            f.write(f'{h.returncode}\n{h.stdout}{h.stderr}')
    hrc, _, htext = open(cache).read().partition('\n')
    n = subprocess.run([compiler, path, '-o', os.path.join(work, name + '.' + tag), '--pipeline', 'typed', '--prelude'], capture_output=True, text=True, cwd=work, timeout=900)
    ntext = n.stdout + n.stderr
    words = words_of(expect)
    alone = port_words_of(expect)
    if words is None:
        hosted_ok = hrc == '0'
        native_ok = n.returncode == 0 if alone is None else n.returncode != 0 and alone in ntext
    else:
        hosted_ok = hrc != '0' and words in htext
        native_ok = n.returncode != 0 and words in ntext
    return name, hosted_ok, native_ok, hrc, htext, n.returncode, ntext
selected = [case for case in cases if not only or case[0] in only]
expects = {name: expect for name, expect, _ in cases}
invalid = failed = False
with concurrent.futures.ThreadPoolExecutor(int(os.environ.get('BOUNDARY_PAR', '4'))) as pool:
    for name, hosted_ok, native_ok, hrc, htext, nrc, ntext in pool.map(run, selected):
        if not hosted_ok:
            print(f'INVALID {name}: hosted (rc {hrc}) does not do what the case says: ' + re.sub(r'\s+', ' ', htext)[:300])
            invalid = True
        elif not native_ok:
            print(f'FAIL {name}: native rc {nrc}: ' + re.sub(r'\s+', ' ', ntext)[:300])
            failed = True
        else:
            print(f'{name}: ' + ('the port alone refuses it' if port_words_of(expects[name]) else 'hosted and native agree'))
print(f'{len(selected)} cases')
sys.exit(2 if invalid else 1 if failed else 0)
PY
}
build_compiler "$WORK/boundary-compiler$EXE" "$WORK/boundary-compiler.log" || { echo 'FAIL: native compiler tool did not build'; cat "$WORK/boundary-compiler.log"; exit 1; }
run_boundary_cases "$WORK/boundary-compiler$EXE" || { echo 'FAIL: Share boundary cases'; exit 1; }

# A mutant is caught only if it compiles and the cases it should change no longer agree with hosted.
check_boundary_mutation() {
  local tag="$1"; shift
  if ! build_compiler "$WORK/$tag-compiler$EXE" "$WORK/$tag.build"; then
    echo "INVALID: $tag compiler did not build"; cat "$WORK/$tag.build"; return 2
  fi
  local out rc=0
  out="$(run_boundary_cases "$WORK/$tag-compiler$EXE" "$@")" || rc=$?
  if [ "$rc" -eq 1 ]; then
    printf '%s\n' "$out" | grep '^FAIL ' | head -3
    return 1
  fi
  printf '%s\n' "$out" | tail -n 3
  echo "INVALID: $tag still agrees with hosted on $*"
  return 0
}
prove_mutation "an owning type's block asks nothing" "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    return unless thread || definition.share_annotated || !definition.share_crossing.nil? || !definition.share_elements.nil? || !owning.nil?' \
  '    return unless thread || definition.share_annotated || !definition.share_crossing.nil? || !definition.share_elements.nil?' -- \
  check_boundary_mutation m-owning lock_box_capture get_answer_box mutex_new_array lock_const_array unit_new_box lock_self_ivar || exit 1
prove_mutation 'IyiThread.start is no boundary' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    return false unless definition.name == "start" && owner.is_a?(MetaclassType)' '    return false unless owner.is_a?(MetaclassType) && definition.name == "never"' -- \
  check_boundary_mutation m-thread thread_box thread_assigned_after thread_const_array thread_self_ivar thread_forwarded new_nested_inner || exit 1
prove_mutation 'a spawn(unit: :new) block asks nothing' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        proof = spawn_boundary_proof(call, "new")' '        proof = ShareProof.new(nil, nil)' -- \
  check_boundary_mutation m-new new_box_local new_generic_wrap new_const_array new_assigned_after new_self_ivar new_forwarded_proc new_class_var_written || exit 1
prove_mutation 'a spawn(in: u) block asks nothing' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        proof = spawn_boundary_proof(call, "in")' '        proof = ShareProof.new(nil, nil)' -- \
  check_boundary_mutation m-in in_box_local in_answer_array in_forwarded_proc || exit 1
prove_mutation 'what a task of a Unit answers is not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      answer = unit_answer_proof(call)
      return answer if answer.reason || answer.uncertain' '      answer = ShareProof.new(nil, nil)' -- \
  check_boundary_mutation m-answer in_answer_array || exit 1
prove_mutation 'what a block behind a lock answers is not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        if why = proven.reason
          answer = ' '        if why = (false ? proven.reason : nil)
          answer = ' -- \
  check_boundary_mutation m-lock-answer get_answer_box || exit 1
prove_mutation 'the arguments a @[Share] def hands to other threads are not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    proof = crossing_proof(call, definition, owner)
    return proof if proof.reason || proof.uncertain' '    proof = ShareProof.new(nil, nil)' -- \
  check_boundary_mutation m-crossing sdef_crossing_box sdef_crossing_serial_box sdef_crossing_named || exit 1
prove_mutation 'the values a @[Share] def hands its block are not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    proof = elements_proof(call, definition, owner)
    return proof if proof.reason || proof.uncertain' '    proof = ShareProof.new(nil, nil)' -- \
  check_boundary_mutation m-elements sdef_elements_box sdef_elements_twin parallel_box_element parallel_forwarded_box || exit 1
prove_mutation 'any number keeps a call on the caller'"'"'s thread' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    literal.kind != NumberKind::F32 && literal.kind != NumberKind::F64 && literal.value == "1"' \
  '    literal.kind != NumberKind::F32 && literal.kind != NumberKind::F64' -- \
  check_boundary_mutation m-serial-any sdef_serial_two || exit 1
prove_mutation 'a def whose serial parameter is not given the literal 1 is not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    return false unless value && value.is_a?(NumberLiteral)' '    return true unless value && value.is_a?(NumberLiteral)' -- \
  check_boundary_mutation m-serial-var sdef_serial_variable sdef_serial_default || exit 1
prove_mutation 'a proc given as a block is always the def'"'"'s own block' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      if forwarded.is_a?(Var) && walk_trusted?(forwarded.as(Var).name)' '      if forwarded.is_a?(Var)' -- \
  check_boundary_mutation m-forwarded new_forwarded_proc in_forwarded_proc thread_forwarded lock_forwarded sdef_forwarded || exit 1
prove_mutation 'a block parameter the def assigns is still its own block' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '  return false unless kept || crossed
  assigned = AssignedNames.new
  definition.body.accept(assigned)
  !assigned.names.includes?(name)' '  kept || crossed' -- \
  check_boundary_mutation m-trusted sdef_block_reassigned || exit 1
prove_mutation 'the keyword self written in a block captures nothing' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      capture_self if @typeof_depth == 0' '      nil' -- \
  check_boundary_mutation m-self-keyword new_self_keyword || exit 1
prove_mutation 'a constant that is another constant is a state of its own' "$REPO/src/compiler/semantic/reach_proof.iyi" \
  '    join_other_names
    walk' '    walk' -- \
  check_boundary_mutation m-other-names claim_other_name claim_class_var_name || exit 1
prove_mutation 'a cell only a pointer writes is raced on' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '      next if write.by_pointer || ' '      next if ' -- \
  check_boundary_mutation m-pointer-cell new_cell_pointer || exit 1
prove_mutation "a module's includers are not asked" "$REPO/src/compiler/semantic/share.iyi" \
  '      TypeIntersect.add_including_types(type, members)' '      nil' -- \
  check_boundary_mutation m-module-members new_module_field new_trait_channel || exit 1
prove_mutation 'an initialize run again assigns nothing' "$REPO/src/compiler/semantic/share.iyi" \
  '            again = name if scanner.initializes && again.nil?' '            nil' -- \
  check_boundary_mutation m-initialize-again new_initialize_again || exit 1
prove_mutation 'an initialize another object runs assigns nothing' "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "      @program.initialized_again[owner.object_id] = by.name.split(':').first" '      nil' -- \
  check_boundary_mutation m-initialize-by-another new_initialize_by_another || exit 1
prove_mutation 'what an initialize assigns late is assigned before anyone has the object' "$REPO/src/compiler/semantic/share.iyi" \
  '        late_writes(type, module_owner, found) unless type.struct?' '        nil' -- \
  check_boundary_mutation m-initialize-late new_initialize_kept_block new_initialize_self_left || exit 1
prove_mutation 'every method initialize calls hands self on' "$REPO/src/compiler/semantic/share.iyi" \
  '    @leaked = true if hands_on?(target)' '    @leaked = true' -- \
  check_boundary_mutation m-initialize-calls new_initialize_whole || exit 1
prove_mutation 'an object that keeps self hands it on' "$REPO/src/compiler/semantic/share.iyi" \
  '    if target.is_a?(InstanceVar) && made.is_a?(Call) && keeps_self?(made)' '    if target.is_a?(InstanceVar) && made.is_a?(Call) && false' -- \
  check_boundary_mutation m-initialize-child new_initialize_child || exit 1
prove_mutation 'a proc a field keeps hands self on' "$REPO/src/compiler/semantic/share.iyi" \
  '      @held = true if @leaked
      @leaked = false' '      @held = true if @leaked' -- \
  check_boundary_mutation m-initialize-proc new_initialize_shared_proc || exit 1
prove_mutation 'a value behind a lock may be module state too' "$REPO/src/compiler/semantic/spawn_notes.iyi" \
  '    refuse_shared_value(visitor, root, analysis)' '    nil' -- \
  check_boundary_mutation m-shared-value mutex_module_state unit_module_state_kept mutex_module_state_stored || exit 1
prove_mutation 'what a block behind a lock answers becomes its value' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  "      answers = metaclass || definition.name.split(':').first == \"update\"" '      answers = true' -- \
  check_boundary_mutation m-lock-keeps mutex_module_state_copied || exit 1
prove_mutation 'every constant is made before the first task' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '      @root.accept(order)
      @order = order' '      @order = order' -- \
  check_boundary_mutation m-late-constant new_late_constant || exit 1
prove_mutation 'every constant may be made by a task' "$REPO/src/compiler/semantic/share_reach.iyi" \
  'late[entry[1].object_id] = entry[1] if entry[0] > start' 'late[entry[1].object_id] = entry[1]' -- \
  check_boundary_mutation m-early-constant new_early_constant new_constant_between || exit 1
prove_mutation 'a block may run before the statement that makes it' "$REPO/src/compiler/semantic/share_reach.iyi" \
  '    start = order.start_from(made_at(block_def, order))' '    start = order.start_from(0)' -- \
  check_boundary_mutation m-block-earlier new_constant_between || exit 1
prove_mutation 'a call on a union crosses no boundary' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      targets.each do |target|
        check_boundary(' '      targets[0, 0].each do |target|
        check_boundary(' -- \
  check_boundary_mutation m-union union_lock union_lock_second union_answer union_shared_def union_thread || exit 1
prove_mutation 'a spawn on a union is placed as it is written, whatever it names' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    if several && (named.nil? || named.empty?)' '    if several' -- \
  check_boundary_mutation m-union-spawn union_new union_unit_answer || exit 1
prove_mutation "a member's def answers what the call on the union does" "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  'target.receiver, target.return_type, on_union' 'target.receiver, @visitor.type_of?(call), on_union' -- \
  check_boundary_mutation m-union-answer union_fine || exit 1
prove_mutation 'a task of a union answers what the call does' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        proof = task_answer_proof(call, target.return_type)' '        proof = task_answer_proof(call, @visitor.type_of?(call))' -- \
  check_boundary_mutation m-union-task union_unit_answer || exit 1
prove_mutation "a Unit's subclass is a Unit" "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      return owner if owner.reason || owner.uncertain' '      nil' -- \
  check_boundary_mutation m-unit-subclass in_unit_subclass || exit 1
prove_mutation 'a thread-local may hold a reference' "$REPO/src/compiler/semantic/thread_locals.iyi" \
  '      next unless held = reference_in(type)' '      next unless (held = reference_in(type)) && false' -- \
  check_boundary_mutation m-thread-local thread_local_string thread_local_guessed thread_local_struct || exit 1
prove_mutation "a struct's fields are not asked for a reference" "$REPO/src/compiler/semantic/thread_locals.iyi" \
  '      type.struct? ? in_fields(name, type.all_instance_vars) : "#{name} is a class"
    else' '      type.struct? ? nil : "#{name} is a class"
    else' -- \
  check_boundary_mutation m-thread-local-struct thread_local_struct || exit 1
prove_mutation 'what a trusted type guards is read from any module' "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '          kept = trusted && (owns || (held ? !@share.witness(held).nil? : false))' '          kept = false' -- \
  check_boundary_mutation m-guarded-field unit_of_subclass mutex_field_read || exit 1
prove_mutation 'a size is assigned from any module' "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '    if target.is_a?(InstanceVar) && (guards = @guards) && (field = guards[target.name]?)' '    if target.is_a?(InstanceVar) && (guards = @guards) && (field = guards["none"]?)' -- \
  check_boundary_mutation m-assigned-size array_size_assigned || exit 1
prove_mutation "a trusted type's own methods are anyone's" "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '      calls_in(node, target) if kept_method?(target)
' '' -- \
  check_boundary_mutation m-own-method list_adopts_in_impl || exit 1
prove_mutation 'a local assigned after the block crosses is not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        if why = assigned_once_reason(walk, capture, proc_def, start, boundary)' '        if why = (false ? assigned_once_reason(walk, capture, proc_def, start, boundary) : nil)' -- \
  check_boundary_mutation m-assigned new_assigned_after new_assigned_inside new_in_loop thread_assigned_after thread_assigned_inside sdef_assigned_inside || exit 1
prove_mutation 'a refused call inside a block is not the one named' "$REPO/src/compiler/semantic/spawn_notes.iyi" \
  '  def visit(node : Call) : Bool
    expanded = node.expanded' '  def visit(node : Call) : Bool
    end_visit(node) unless node.expanded
    expanded = node.expanded' -- \
  check_boundary_mutation m-inner new_nested_inner new_nested_inner_unit || exit 1
prove_mutation 'a call is named by the type that declares its def, not the type it is called on' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    return receiver if receiver
    owner = @visitor.program.def_owner(definition)' '    owner = @visitor.program.def_owner(definition)
    return owner.as(Type) if owner' -- \
  check_boundary_mutation m-owner parallel_box_element parallel_box_capture parallel_forwarded_box || exit 1
prove_mutation 'the self of an owning type'"'"'s block is not asked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    if self_type = walk.self_capture
      proof = @share.proof(self_type)
      if why = proof.reason
        return ShareProof.new("#{subject} captures `self : #{TypeRenderer.type_name(self_type)}`, which is not Share: #{why}; #{consequence}", nil)' \
  '    if self_type = (false ? walk.self_capture : nil)
      proof = @share.proof(self_type)
      if why = proof.reason
        return ShareProof.new("#{subject} captures `self : #{TypeRenderer.type_name(self_type)}`, which is not Share: #{why}; #{consequence}", nil)' -- \
  check_boundary_mutation m-owning-self lock_self_ivar || exit 1
prove_mutation 'a def'"'"'s @[Share(crossing:)] is not read' "$REPO/src/compiler/semantic/top_level.iyi" \
  '          node.share_crossing = crossing' '          nil' -- \
  check_boundary_mutation m-crossing-parse sdef_crossing_box sdef_crossing_serial_box || exit 1
prove_mutation 'a block of a @[Share] def that keeps one is not a boundary' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    node.share_annotated = block_kept' '    node.share_annotated = false' -- \
  check_boundary_mutation m-share-block sdef_box sdef_serial_two sdef_assigned_inside || exit 1
prove_mutation 'a @[Share] def that keeps no block is accepted' "$REPO/src/compiler/semantic/top_level.iyi" \
  '    unless block_kept || !node.share_crossing.nil?' '    unless true' -- \
  check_boundary_mutation m-share-no-block share_no_block || exit 1
prove_mutation 'a call no one typed in a branch hosted folded away stops the block being known' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    unavailable(description) unless @untransformed' '    unavailable(description)' -- \
  check_boundary_mutation m-untyped new_dead_untyped_branch || exit 1
prove_mutation 'an untyped call in a folded branch hides its typed operands' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      untyped("untyped call argument")
        return unless @untransformed' '      untyped("untyped call argument")
        return' -- \
  check_boundary_mutation m-untyped-arg untyped_parent_thread untyped_parent_new untyped_parent_lock untyped_parent_else untyped_parent_operand || exit 1
prove_mutation 'an untyped call in a folded branch is not walked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      untyped("untyped Call `#{node.name}` at #{node.location}")
      return unless @untransformed' '      untyped("untyped Call `#{node.name}` at #{node.location}")
      return' -- \
  check_boundary_mutation m-untyped-call untyped_parent_call_itself || exit 1
prove_mutation 'an untyped condition in a folded branch hides what it guards' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        untyped("untyped If condition")
        return unless @untransformed' '        untyped("untyped If condition")
        return' -- \
  check_boundary_mutation m-untyped-if untyped_parent_if_cond || exit 1
prove_mutation 'an untyped loop condition in a folded branch hides its body' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        untyped("untyped While condition")
        return unless @untransformed' '        untyped("untyped While condition")
        return' -- \
  check_boundary_mutation m-untyped-while untyped_parent_while_cond || exit 1
prove_mutation 'a statement nobody typed in a folded branch hides those after it' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '          break unless @untransformed
        end
        walk(child)' '          break
        end
        walk(child)' -- \
  check_boundary_mutation m-untyped-statement untyped_parent_statement || exit 1
prove_mutation 'an assignment of an untyped value in a folded branch is not walked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        untyped("untyped assignment value")
        return unless @untransformed' '        untyped("untyped assignment value")
        return' -- \
  check_boundary_mutation m-untyped-assign untyped_parent_assign || exit 1
prove_mutation 'an untyped tuple element in a folded branch hides the others' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        untyped("untyped tuple element")
        return unless @untransformed' '        untyped("untyped tuple element")
        return' -- \
  check_boundary_mutation m-untyped-tuple untyped_parent_tuple || exit 1
prove_mutation 'a receiverless call in a subclass of an owning type is the parent'"'"'s' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    if call.obj.nil? && @self_type && owner && !owner.is_a?(SemanticProgram)
      # A def a file'"'"'s module holds (every top-level def of a module file) is no method of self'"'"'s type.
      file_module = owner.is_a?(ModuleType) && owner.as(ModuleType).iyi_unit
      return @self_type unless file_module
    end' '    nil' -- \
  check_boundary_mutation m-self-owner subclass_owning_receiverless owning_receiverless_forwarded || exit 1
prove_mutation 'a parenthesised 1 is not the serial literal' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    while value && value.is_a?(Expressions) && value.as(Expressions).expressions.size == 1' '    while false && value && value.is_a?(Expressions) && value.as(Expressions).expressions.size == 1' -- \
  check_boundary_mutation m-serial-paren sdef_serial_parenthesised || exit 1
prove_mutation 'a spawn that reads a local under an untyped parent in a folded branch runs in parallel' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      untyped("untyped call argument")
        return unless @untransformed' '      untyped("untyped call argument")
        return' -- check_site_mutation untyped_parent pooled m-untyped-parent "$cleanup" || exit 1
prove_mutation 'the block of an untyped call in a folded branch is not walked' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    @as_written += 1 if inlined
    walk(body)' '    @as_written += 1 if inlined
    nil' -- \
  check_boundary_mutation m-untyped-block untyped_parent_block || exit 1
prove_mutation 'a spawn that reads a local in the block of an untyped call in a folded branch runs in parallel' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    @as_written += 1 if inlined
    walk(body)' '    @as_written += 1 if inlined
    nil' -- check_site_mutation untyped_block pooled m-untyped-block-site "$cleanup" || exit 1
prove_mutation 'a name read in a block nobody typed is no closured read' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        return unless binding.captured || (@as_written > 0 && @typeof_depth == 0)' '        return unless binding.captured' -- \
  check_boundary_mutation m-inlined-read untyped_parent_block || exit 1
prove_mutation 'a parameter of a block nobody typed does not shadow the enclosing local of its name' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    return if @shadowed.includes?(node.name)' '    nil' -- \
  check_boundary_mutation m-param-shadow untyped_parent_block_param || exit 1
prove_mutation 'the block of a call with an untyped operand is as typed as a call with all typed' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      walk_block(block, !operands_untyped && !macro_call)' '      walk_block(block, true)' -- \
  check_boundary_mutation m-operand-inlined untyped_operand_block || exit 1
prove_mutation 'the parameters of an untyped block in a folded branch are no names hosted meets' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    names.each { |name| variable(Var.new(name)) }' '    nil' -- \
  check_boundary_mutation m-block-params untyped_parent_block_param_closured untyped_parent_block_param_closured_yield || exit 1
prove_mutation 'a parameter met by name inside a block nobody typed is a closured read' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    depth = @as_written
    @as_written = 0' '    depth = @as_written' -- \
  check_boundary_mutation m-declared-depth untyped_nested_block_param || exit 1
prove_mutation 'a macro site in a folded branch is not known' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        walk(expanded)
      end
      return
    end
    if node.is_a?(Call)' '        walk(expanded)
      else
        unavailable("conditionally retained expansion")
      end
      return
    end
    if node.is_a?(Call)' -- \
  check_boundary_mutation m-macro-unknown macro_sibling_in_folded_branch || exit 1
prove_mutation 'a def a module file holds is a method of self'"'"'s type' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '      return @self_type unless file_module' '      return @self_type' -- \
  check_boundary_mutation m-file-module owning_module_helper || exit 1
prove_mutation 'a def a module file holds is a method of its type in the words' "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    function = metaclass || (owner.is_a?(ModuleType) && owner.as(ModuleType).iyi_unit)' '    function = metaclass' -- \
  check_boundary_mutation m-function-name module_function_name || exit 1
printf '%s\n' 'spawn Share placement: hosted/native comparisons and mutation passed'

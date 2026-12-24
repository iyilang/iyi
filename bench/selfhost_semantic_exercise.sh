#!/usr/bin/env bash
# Fails when the iyi semantic declaration or expression pass stops agreeing
# with the one it replaces.
#
# Every fixture is analyzed twice, once by each implementation, dumped in one
# text form, and required byte-identical.
#
# The mutation proofs follow the rule the other selfhost gates use: the patched
# file is compared against the original, and a patch that matched nothing is
# reported as proving nothing rather than passing quietly.
#
#   bash bench/selfhost_semantic_exercise.sh
set -u
status=0
diverged=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")"
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bin/iyi"
HOSTED_COMPILER="$REPO/bin/crystal"
SEM="$REPO/src/compiler/semantic/top_level.iyi"
SEM_MAIN="$REPO/src/compiler/semantic/main_visitor.iyi"
SEM_REC="$REPO/src/compiler/semantic/recursive_struct_checker.iyi"
SEM_ABS="$REPO/src/compiler/semantic/abstract_def_checker.iyi"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")"
trap 'rm -rf "$WORK"' EXIT

. "$REPO/bench/lib/mutation.sh"

echo "== 1. Building and running the semantic visitor exercise"
"$IYI" build -o "$WORK_NATIVE/exercise$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" || exit 1
"$WORK/exercise$EXE" > "$WORK/plain.out" 2>&1 || { cat "$WORK/plain.out"; exit 1; }
cat "$WORK/plain.out"
if ! grep -qF "ALL SELFHOST SEMANTIC CHECKS PASSED SUCCESSFULLY!" "$WORK/plain.out"; then
  echo "  EXERCISE FAILED"
  status=1
fi

echo "== Search paths for declaration imports"
if ! IYI_PATH="$REPO_NATIVE/bench/fixtures/semdecl_order_superclass" "$WORK/exercise$EXE" \
  -e 'import valueunit::{Value}' > "$WORK/import.out" 2>&1 ||
  ! grep -Fq 'Def: weight' "$WORK/import.out"; then
  echo "  FAILED: the declaration driver did not search IYI_PATH"
  cat "$WORK/import.out"
  exit 1
fi
if env -u CRYSTAL_PATH IYI_PATH="" "$WORK/exercise$EXE" \
  -e 'import valueunit::{Value}' > "$WORK/import-missing.out" 2>&1; then
  echo "  FAILED: an unavailable import was accepted"
  exit 1
fi
echo "  IYI_PATH import resolved and the missing-path control refused"

echo
echo "== 2. Semantic declaration comparison against the front end being replaced"
cat <<'HOSTED_GOLDEN_SCRIPT' > "$WORK/dump_hosted_sem.cr"
require "compiler/requires"

filename = ARGV[0]
src = File.read(filename)

def dump_def(d : Iyi::Def, io : IO, indent : String)
  io << indent << "Def: " << (d.receiver ? "self." : "") << d.name << "\n"
  vis_str = case d.visibility
            when .private? then "private"
            else                "public"
            end
  io << indent << "  visibility: " << vis_str << "\n"
  io << indent << "  abstract: " << d.abstract? << "\n"
  args_strs = d.args.map do |arg|
    s = arg.name
    s += " : #{arg.restriction}" if arg.restriction
    s += " = #{arg.default_value}" if arg.default_value
    s
  end
  io << indent << "  args: [" << args_strs.join(", ") << "]\n"
  ret_str = d.return_type ? d.return_type.to_s : "nil"
  ret_str = ret_str.sub(/^::/, "")
  io << indent << "  return_type: " << ret_str << "\n"
end

def dump_type(t : Iyi::Type, io : IO, indent : String)
  full_name = t.is_a?(Iyi::NamedType) ? t.full_name : t.to_s
  kind = case t
         when Iyi::EnumType then "enum"
         when Iyi::TraitType then "trait"
         when Iyi::ClassType then t.struct? ? "struct" : "class"
         when Iyi::ModuleType then "module"
         when Iyi::AliasType then "alias"
         when Iyi::Const then "constant"
         else "type"
         end
  io << indent << "Type: " << full_name << " (" << kind << ")\n"
  vis_str = (t.is_a?(Iyi::NamedType) && t.private?) ? "private" : "public"
  io << indent << "  visibility: " << vis_str << "\n"
  io << indent << "  abstract: " << t.abstract? << "\n"

  if t.is_a?(Iyi::GenericType)
    io << indent << "  type_vars: [" << t.type_vars.join(", ") << "]\n"
  end

  if t.is_a?(Iyi::ClassType) && (sc = t.superclass)
    io << indent << "  superclass: " << sc.to_s << "\n"
  end

  if t.is_a?(Iyi::ModuleType) && !t.parents.empty?
    io << indent << "  parents: [" << t.parents.map(&.to_s).sort.join(", ") << "]\n"
  end

  if t.is_a?(Iyi::TraitType)
    if t.is_a?(Iyi::TraitSupertraits) && (st = t.supertraits) && !st.empty?
      io << indent << "  supertraits: [" << st.map(&.to_s).sort.join(", ") << "]\n"
    end
    if t.is_a?(Iyi::GenericTraitType) && !t.assoc_types.empty?
      io << indent << "  assoc_types: [" << t.assoc_types.sort.join(", ") << "]\n"
    end
  end

  if t.is_a?(Iyi::EnumType)
    members = t.types.map do |k, v|
      val_s = v.as(Iyi::Const).value.to_s
      val_s = val_s.split('_').first if val_s.includes?('_')
      "#{k}=#{val_s}"
    end.sort
    io << indent << "  enum_members: [" << members.join(", ") << "]\n"
  end

  if t.is_a?(Iyi::AliasType)
    t.process_value
    io << indent << "  aliased_type: " << t.aliased_type.to_s << "\n"
  end

  if t.is_a?(Iyi::Const)
    io << indent << "  const_value: " << t.value.to_s << "\n"
  end

  if t.is_a?(Iyi::ModuleType)
    all_defs = [] of Iyi::Def
    t.defs.try &.each_value { |list| list.each { |item| all_defs << item.def } }
    if (meta = t.metaclass) && meta.is_a?(Iyi::ModuleType)
      meta.defs.try &.each_value do |list|
        list.each do |item|
          next if item.def.name == "allocate"
          next if item.def.name == "new" && t.is_a?(Iyi::EnumType)
          all_defs << item.def
        end
      end
    end
    all_defs.sort_by! { |d| "#{d.receiver ? "self." : ""}#{d.name}" }
    all_defs.each do |d|
      dump_def(d, io, "#{indent}  ")
    end
  end

  if t.is_a?(Iyi::NamedType) && !t.is_a?(Iyi::EnumType)
    t.types.keys.sort.each do |subname|
      sub = t.types[subname]
      dump_type(sub, io, "#{indent}  ")
    end
  end
end

def dump_typed_node(node : Iyi::ASTNode, io : IO, indent : String = "")
  type_str = node.type?.try { |t| t.is_a?(Iyi::NamedType) ? t.full_name : t.to_s } || "nil"
  type_str = type_str.sub(/^::/, "")
  node_name = node.class.name.sub(/^Iyi::/, "")
  io << indent << node_name << ": " << type_str << "\n"

  case node
  when Iyi::Expressions
    node.expressions.each { |e| dump_typed_node(e, io, indent + "  ") }
  when Iyi::Assign
    io << indent << "  target:\n"
    dump_typed_node(node.target, io, indent + "    ")
    io << indent << "  value:\n"
    dump_typed_node(node.value, io, indent + "    ")
  when Iyi::Var, Iyi::InstanceVar, Iyi::ClassVar
    io << indent << "  name: " << node.name << "\n"
  when Iyi::Path
    io << indent << "  names: [" << node.names.join("::") << "]\n"
  when Iyi::NumberLiteral
    io << indent << "  value: " << node.to_s << "\n"
  when Iyi::StringLiteral, Iyi::BoolLiteral, Iyi::CharLiteral, Iyi::SymbolLiteral, Iyi::NilLiteral
    io << indent << "  value: " << node.to_s << "\n"
  when Iyi::If
    io << indent << "  cond:\n"
    dump_typed_node(node.cond, io, indent + "    ")
    io << indent << "  then:\n"
    dump_typed_node(node.then, io, indent + "    ")
    if els = node.else
      io << indent << "  else:\n"
      dump_typed_node(els, io, indent + "    ")
    end
  when Iyi::While
    io << indent << "  cond:\n"
    dump_typed_node(node.cond, io, indent + "    ")
    io << indent << "  body:\n"
    dump_typed_node(node.body, io, indent + "    ")
  when Iyi::Yield
    unless node.exps.empty?
      io << indent << "  yield_exps:\n"
      node.exps.each { |e| dump_typed_node(e, io, indent + "    ") }
    end
  when Iyi::Return
    if exp = node.exp
      io << indent << "  exp:\n"
      dump_typed_node(exp, io, indent + "    ")
    end
  when Iyi::Call
    io << indent << "  name: " << node.name << "\n"
    if obj = node.obj
      io << indent << "  obj:\n"
      dump_typed_node(obj, io, indent + "    ")
    end
    unless node.args.empty?
      io << indent << "  args:\n"
      node.args.each { |a| dump_typed_node(a, io, indent + "    ") }
    end
    if block = node.block
      io << indent << "  block:\n"
      dump_typed_node(block, io, indent + "    ")
    end
    if (defs = node.target_defs) && (td = defs.first?) && td.name != "new"
      io << indent << "  target_def: " << td.name << ": " << (td.type?.try(&.to_s) || "nil") << "\n"
      if body = td.body
        io << indent << "  target_body:\n"
        dump_typed_node(body, io, indent + "    ")
      end
    end
  when Iyi::Block
    unless node.args.empty?
      io << indent << "  block_args: [" << node.args.map { |a| "#{a.name}: #{a.type?}" }.join(", ") << "]\n"
    end
    io << indent << "  body:\n"
    dump_typed_node(node.body, io, indent + "    ")
  when Iyi::Def
    io << indent << "  name: " << node.name << "\n"
  when Iyi::ClassDef
    io << indent << "  name: " << node.name.to_s << "\n"
  end
end

begin
  parser = Iyi::Parser.new(src)
  parser.filename = filename
  node = parser.parse

  if ARGV.size > 1 && ARGV[1] == "--expr"
    program = Iyi::Program.new
    # An imported unit resolves from the entry's directory, so a fixture that imports
    # names its file. Only then: the entry's file name also adds its declared-ivar setup
    # to the typed tree, which the other expression fixtures were measured without.
    program.filename = filename if src.includes?("\nimport ") || src.starts_with?("import ")
    node = program.normalize(node)
    node = program.semantic(node)
    dump_typed_node(node, STDOUT)
    exit 0
  end

  program = Iyi::Program.new
  program.filename = filename
  initial_types = program.types.keys.to_set
  visitor = Iyi::TopLevelVisitor.new(program)
  node.accept(visitor)

  if pdefs = program.defs
    top_defs = [] of Iyi::Def
    pdefs.each_value { |list| list.each { |item| top_defs << item.def } }
    top_defs.sort_by!(&.name)
    top_defs.each do |d|
      dump_def(d, STDOUT, "")
    end
  end

  user_types = program.types.reject { |k, _| initial_types.includes?(k) }
  user_types.keys.sort.each do |name|
    t = user_types[name]
    dump_type(t, STDOUT, "")
  end
rescue ex : Iyi::TypeException
  first_line = ex.message.to_s.lines.first? || ""
  # An error in an imported file arrives wrapped in `while importing "X"`, and one in a def's body or a yielded
  # block in `instantiating 'f()'` frames; the port is compared with the diagnostic itself, as `iyi doc` reports it.
  # Iyi.deepest_error would go one step further on a frozen-type refusal: hosted's set_type_from hangs the owner
  # trace on it (a MethodTraceException, which has no message), so the walk stops at the error carrying a trace.
  if first_line.starts_with?("while importing ") || first_line.starts_with?("instantiating ")
    diagnostic : Exception = ex
    loop do
      nested = diagnostic.responds_to?(:inner) ? diagnostic.inner : nil
      nested ||= diagnostic.cause
      break unless nested.is_a?(Iyi::Error | Iyi::CodeError) && !nested.is_a?(Iyi::MethodTraceException)
      diagnostic = nested
    end
    first_line = diagnostic.message.to_s.lines.first? || ""
  end
  puts "ERROR: #{first_line}"
rescue ex : Exception
  first_line = ex.message.to_s.lines.first? || ""
  puts "ERROR: #{first_line}"
end
HOSTED_GOLDEN_SCRIPT

LLVM_CONFIG="${LLVM_CONFIG:-$(command -v llvm-config || true)}" \
  CRYSTAL_PATH="$REPO_NATIVE/src" "$HOSTED_COMPILER" build -Di_know_what_im_doing \
    -o "$WORK_NATIVE/dump_hosted$EXE" "$WORK_NATIVE/dump_hosted_sem.cr" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
LLVM_CONFIG="${LLVM_CONFIG:-$(command -v llvm-config || true)}" CRYSTAL_PATH="$REPO_NATIVE/src" "$HOSTED_COMPILER" build -Di_know_what_im_doing \
  -o "$WORK_NATIVE/declarations_oracle$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_oracle.cr" || exit 1
"$IYI" build -o "$WORK_NATIVE/declarations_port$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" || exit 1


# compare_all MUTANT_DECLARATIONS MUTANT_EXERCISE [SOURCE MESSAGE-ERE]
# A mutant that refuses a fixture is decisive only when the refusal is the one the proof
# names (expected_refusal) and the unmutated driver dumps the fixture as the oracle does.
compare_all() {
  local rc
  out_status=0
  for fixture in "$REPO"/bench/fixtures/sem_*.iyi; do
    case "$(basename "$fixture")" in
      sem_expr_*)
        continue
        ;;
      sem_err_wrong_arg_count*|sem_err_type_mismatch*|sem_err_undefined_method*|sem_err_cvar_*|sem_err_recursive_*|sem_err_ivar_*|sem_err_top_level_*|sem_err_ambiguous_call*|sem_err_no_overload_matches*|sem_err_class_nil*|sem_err_class_symbol*|sem_err_static_array_*|sem_err_local_*)
        continue
        ;;
      sem_err_*)
        # Accepted only when neither mode refuses it, as section 4 reads a refusal: some
        # fixtures are refused by expression typing alone (sem_err_import_ambiguous_call,
        # sem_err_indirect_recursive_struct), and the unmutated driver accepts their
        # declarations, which made every mutant read as caught.
        if ! "$2" "$(native_path "$fixture")" --expr 2>&1 | grep -q "iyi: panic:" &&
           ! "$2" "$(native_path "$fixture")" 2>&1 | grep -q "iyi: panic:"; then
          out_status=1
        fi
        continue
        ;;
    esac
    "$1" "$(native_path "$fixture")" > "$WORK/a.ast" 2> "$WORK/a.err"
    rc=$?
    "$WORK/declarations_oracle$EXE" "$(native_path "$fixture")" > "$WORK/b.ast" 2>/dev/null || return 2
    if [ "$rc" -ne 0 ]; then
      if [ -n "${3:-}" ] && expected_refusal "$rc" "$WORK/a.err" "$3" "$4" &&
         "$WORK/declarations_port$EXE" "$(native_path "$fixture")" > "$WORK/base.ast" 2>/dev/null &&
         cmp -s "$WORK/base.ast" "$WORK/b.ast"; then
        echo "decisive: $(basename "$fixture"): refused, though the unmutated driver dumps it as the oracle does: $(refusal_note "$rc" "$WORK/a.err")"
        return 1
      fi
      return 2
    fi
    diff -q "$WORK/a.ast" "$WORK/b.ast" >/dev/null || out_status=1
  done
  return $out_status
}

# Return the first behavioral divergence (1). A failed oracle or a mutant
# that only crashes is invalid (2); a matching mutant returns 0.
# Each run of the mutant is bounded in time, as the port types every one of these fixtures in well under a second: a
# mutant can type without end, and growing as it goes it takes the machine's memory (the mutant that leaves a pass's
# writes in place reached 3 GB in 5 s on sem_expr_declared_chain, and the gate was killed at its 7 GB cap). A run the
# bound ends is a death, not evidence, so a later fixture may still tell the mutant apart.
MUTANT_EXPR_SECONDS=5
compare_expr_all() {
  local fixture err_fixture name rc died=""
  for fixture in "$REPO"/bench/fixtures/sem_expr_*.iyi; do
    name="$(basename "$fixture")"
    if ! "$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr > "$WORK/b_expr.ast" 2> "$WORK/b_expr.err"; then
      echo "hosted dump failed on $name: $(awk 'NR == 1 { print; exit }' "$WORK/b_expr.err")"
      return 2
    fi
    rc=0
    timeout -k 5 "$MUTANT_EXPR_SECONDS" "$1" "$(native_path "$fixture")" --expr > "$WORK/a_expr.ast" 2> "$WORK/a_expr.err" || rc=$?
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
      [ -n "$died" ] || died="$name: not typed within ${MUTANT_EXPR_SECONDS}s"
      continue
    fi
    if [ "$rc" -eq 0 ]; then
      cmp -s "$WORK/a_expr.ast" "$WORK/b_expr.ast" && continue
      echo "decisive: $name: the typed trees differ from the hosted dump"
      return 1
    fi
    if port_refusal "$rc" "$WORK/a_expr.err" &&
       "$WORK/exercise$EXE" "$(native_path "$fixture")" --expr > "$WORK/base_expr.ast" 2>/dev/null &&
       cmp -s "$WORK/base_expr.ast" "$WORK/b_expr.ast"; then
      echo "decisive: $name: refused, and the unmutated driver matches the hosted dump: $(refusal_note "$rc" "$WORK/a_expr.err")"
      return 1
    fi
    [ -n "$died" ] || died="$name: $(refusal_note "$rc" "$WORK/a_expr.err")"
  done
  for err_fixture in "$REPO"/bench/fixtures/sem_err_*.iyi; do
    case "$(basename "$err_fixture")" in
      sem_err_wrong_arg_count*|sem_err_type_mismatch*|sem_err_undefined_method*|sem_err_cvar_*|sem_err_recursive_*|sem_err_ivar_*|sem_err_top_level_*|sem_err_ambiguous_call*|sem_err_no_overload_matches*|sem_err_class_nil*|sem_err_class_symbol*|sem_err_static_array_*|sem_err_local_*)
        if timeout -k 5 "$MUTANT_EXPR_SECONDS" "$1" "$(native_path "$err_fixture")" --expr >/dev/null 2>&1; then
          echo "decisive: $(basename "$err_fixture"): the mutant accepts a program the port rejects"
          return 1
        fi
        ;;
    esac
  done
  if [ -n "$died" ]; then
    echo "not evidence: the mutant died on $died"
    return 2
  fi
  return 0
}

fixture_count=0
total_matched_declarations=0
for fixture in "$REPO"/bench/fixtures/sem_*.iyi; do
  case "$(basename "$fixture")" in
    sem_err_*|sem_expr_*) continue ;;
    # The shared declaration oracle and driver resolve imports and compare
    # whole-program instance variable declarations.
  esac
  fixture_name="bench/fixtures/$(basename "$fixture")"
  port_ok=0
  oracle_ok=0
  "$WORK/declarations_port$EXE" "$(native_path "$fixture")" > "$WORK/iyi.ast" || port_ok=1
  "$WORK/declarations_oracle$EXE" "$(native_path "$fixture")" > "$WORK/hosted.ast" || oracle_ok=1
  if [ "$port_ok" -ne 0 ] || [ "$oracle_ok" -ne 0 ] || ! diff -q "$WORK/iyi.ast" "$WORK/hosted.ast" >/dev/null; then
    echo "  $fixture_name: DECLARATIONS DIFFER"
    diverged=$((diverged + 1))
    diff -u "$WORK/hosted.ast" "$WORK/iyi.ast" | head -20
    status=1
  else
    decl_count=$(awk '/^ *(Type|Def): / { n++ } END { print n+0 }' "$WORK/iyi.ast")
    echo "  $fixture_name: identical ($decl_count declarations match front end)"
    total_matched_declarations=$((total_matched_declarations + decl_count))
  fi
  fixture_count=$((fixture_count + 1))
done
echo "  Parity summary: $((fixture_count - diverged))/$fixture_count feature fixtures match 100% ($total_matched_declarations declarations compared)"

echo
echo "== 3. Typed expression comparison against the front end being replaced"
expr_fixture_count=0
expr_diverged=0
total_matched_expressions=0
for fixture in "$REPO"/bench/fixtures/sem_expr_*.iyi; do
  fixture_name="bench/fixtures/$(basename "$fixture")"
  "$WORK/exercise$EXE" "$(native_path "$fixture")" --expr > "$WORK/iyi_expr.ast"
  "$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr > "$WORK/hosted_expr.ast"
  if ! diff -q "$WORK/iyi_expr.ast" "$WORK/hosted_expr.ast" >/dev/null; then
    echo "  $fixture_name: TYPED EXPRESSIONS DIFFER"
    expr_diverged=$((expr_diverged + 1))
    diff -u "$WORK/hosted_expr.ast" "$WORK/iyi_expr.ast" | head -20
    status=1
  else
    node_count=$("$WORK/exercise$EXE" "$(native_path "$fixture")" --expr-count)
    echo "  $fixture_name: identical ($node_count typed nodes match front end)"
    total_matched_expressions=$((total_matched_expressions + node_count))
  fi
  expr_fixture_count=$((expr_fixture_count + 1))
done
echo "  Parity summary: $((expr_fixture_count - expr_diverged))/$expr_fixture_count typed expression fixtures match 100% ($total_matched_expressions typed nodes compared)"

echo
echo "== 3b. Recursive declared defs that reach each other are typed within a bound"
# bench/fixtures/recursive_declared_cycles.iyi: ten declared defs that each call the other nine and a ladder of
# thirty, every recursive call reached before any return. The port retypes a body whose calls read another type
# than the one it settles at (MainVisitor#recursive_answer); a retyped def that types its callees from the
# declared type again, not from the type their last pass settled at, takes exponential time and memory here.
# The driver types the program (--expr-count: the --expr dumps of both sides follow every call into its target's
# body, so they never end on a recursive def) and must end, with a count, within the bound. What the recursive
# calls are typed is checked against hosted by lower_core 2c2b (lower_recursive_declared_flow).
. "$REPO/bench/lib/bounded_run.sh"
CYCLES_SECONDS=20
CYCLES="$REPO_NATIVE/bench/fixtures/recursive_declared_cycles.iyi"
# cycles_check DRIVER: 0 when DRIVER types the fixture within the bound, 1 when it runs past the bound, 2 when its
# run could not be observed or it refused the fixture.
cycles_check() {
  bounded_run "$CYCLES_SECONDS" "$1" "$WORK/cycles" "$CYCLES" --expr-count
  case $? in
    0) ;;
    1) echo "decisive: recursive_declared_cycles.iyi was not typed within $CYCLES_SECONDS seconds"; return 1 ;;
    *) echo "the run on recursive_declared_cycles.iyi could not be observed"; return 2 ;;
  esac
  if [ "$(cat "$WORK/cycles.status")" != 0 ] || ! grep -Eqx '[1-9][0-9]*' "$WORK/cycles.out"; then
    echo "recursive_declared_cycles.iyi refused: $(head -n 1 "$WORK/cycles.err")"
    return 2
  fi
  return 0
}
check_cycles_unbounded() {
  "$IYI" build -o "$WORK_NATIVE/mut-cycles$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" > "$WORK/mut-cycles.log" 2>&1 || { echo "INVALID MUTANT: visitor driver did not build"; return 0; }
  cycles_check "$WORK/mut-cycles$EXE"
  [ $? -eq 1 ] && return 1
  return 0
}
if cycles_check "$WORK/exercise$EXE"; then
  echo "  bench/fixtures/recursive_declared_cycles.iyi: $(cat "$WORK/cycles.out") typed nodes, within the $CYCLES_SECONDS second bound"
  # The mutant drops the type a retyped def settled at, so the enclosing frame's next pass types it from the
  # declared type again: the same types, exponentially later.
  prove_mutation "a def retyped inside an enclosing recursive frame starts again from its declared type" "$SEM_MAIN" \
    '          if return_fits?(settled_type, seed_contract)' \
    '          if false' -- check_cycles_unbounded || status=1
else
  echo "  FAILED: recursive_declared_cycles.iyi"
  status=1
fi

echo
echo "== 4. Semantic rejection and error checks"
total_err_count=0
matched_err_count=0
for err_fixture in "$REPO"/bench/fixtures/sem_err_*.iyi; do
  total_err_count=$((total_err_count + 1))
  err_name="bench/fixtures/$(basename "$err_fixture")"
  expected_err=$("$WORK/dump_hosted$EXE" "$(native_path "$err_fixture")" --expr 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
  if [ -z "$expected_err" ]; then
    expected_err=$("$WORK/dump_hosted$EXE" "$(native_path "$err_fixture")" 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
  fi
  "$WORK/exercise$EXE" "$(native_path "$err_fixture")" --expr > "$WORK/iyi_err.out" 2>&1
  actual_err=$(grep "iyi: panic:" "$WORK/iyi_err.out" | head -1 | sed 's/.*iyi: panic: //')
  if [ -z "$actual_err" ]; then
    "$WORK/exercise$EXE" "$(native_path "$err_fixture")" > "$WORK/iyi_err.out" 2>&1
    actual_err=$(grep "iyi: panic:" "$WORK/iyi_err.out" | head -1 | sed 's/.*iyi: panic: //')
  fi
  if [ -z "$expected_err" ]; then
    echo "  $err_name: oracle did not reject"
    status=1
  elif [ "$expected_err" = "$actual_err" ]; then
    echo "  $err_name: properly rejected ($actual_err)"
    matched_err_count=$((matched_err_count + 1))
  else
    echo "  $err_name: ERROR MISMATCH"
    echo "    expected: $expected_err"
    echo "    actual:   $actual_err"
    status=1
  fi
done
echo "  Parity summary: $matched_err_count/$total_err_count error fixtures rejected with identical errors"

# An `initialize`, or a value in the body, of an included module (also a generic one's instance) initializes the
# variable a class declares: hosted accepts ivarinit_valid_ancestors.iyi, so the port must.
ivarinit_hosted_err=$("$WORK/dump_hosted$EXE" "$REPO_NATIVE/bench/fixtures/ivarinit_valid_ancestors.iyi" --expr 2>&1 | grep "^ERROR:" | head -1)
"$WORK/exercise$EXE" "$REPO_NATIVE/bench/fixtures/ivarinit_valid_ancestors.iyi" --expr > "$WORK/ivarinit_valid.out" 2>&1
ivarinit_port_rc=$?
if [ -z "$ivarinit_hosted_err" ] && [ "$ivarinit_port_rc" -eq 0 ]; then
  echo "  bench/fixtures/ivarinit_valid_ancestors.iyi: accepted, as hosted accepts it"
else
  echo "  bench/fixtures/ivarinit_valid_ancestors.iyi: NOT ACCEPTED AS HOSTED ACCEPTS IT (hosted: ${ivarinit_hosted_err:-accepts}; port exit $ivarinit_port_rc: $(grep 'iyi: panic:' "$WORK/ivarinit_valid.out" | head -1))"
  status=1
fi

# Every variable of ivarinit_valid_nilable.iyi is assigned by an initialize, left to another one (`super`, `initialize`,
# `previous_def`), written nilable, or given a value in the body, or its initialize is one a later def replaced: hosted
# accepts it, so the port must.
ivarinit_nilable_hosted_err=$("$WORK/dump_hosted$EXE" "$REPO_NATIVE/bench/fixtures/ivarinit_valid_nilable.iyi" --expr 2>&1 | grep "^ERROR:" | head -1)
"$WORK/exercise$EXE" "$REPO_NATIVE/bench/fixtures/ivarinit_valid_nilable.iyi" --expr > "$WORK/ivarinit_nilable.out" 2>&1
ivarinit_nilable_rc=$?
if [ -z "$ivarinit_nilable_hosted_err" ] && [ "$ivarinit_nilable_rc" -eq 0 ]; then
  echo "  bench/fixtures/ivarinit_valid_nilable.iyi: accepted, as hosted accepts it"
else
  echo "  bench/fixtures/ivarinit_valid_nilable.iyi: NOT ACCEPTED AS HOSTED ACCEPTS IT (hosted: ${ivarinit_nilable_hosted_err:-accepts}; port exit $ivarinit_nilable_rc: $(grep 'iyi: panic:' "$WORK/ivarinit_nilable.out" | head -1))"
  status=1
fi

# Hosted check_automatic_cast turns a symbol written to a local of an enum type into the member, and the port does too
# (t18-prv). Hosted's own dump types the declaration node (Color | Symbol), a typing hosted's code generator then fails on,
# so the typed trees cannot be compared and the fixture is not a sem_expr_ one: the port must accept it.
"$WORK/exercise$EXE" "$REPO_NATIVE/bench/fixtures/sem_local_symbol_enum.iyi" --expr > "$WORK/symbol_enum.out" 2>&1
symbol_enum_err=$(grep "iyi: panic:" "$WORK/symbol_enum.out" | head -1 | sed 's/.*iyi: panic: //')
if [ -z "$symbol_enum_err" ]; then
  echo "  bench/fixtures/sem_local_symbol_enum.iyi: accepted, the symbol is the member"
else
  echo "  bench/fixtures/sem_local_symbol_enum.iyi: NOT ACCEPTED: $symbol_enum_err"
  status=1
fi

# A write to a declared local that only a macro expanded while typing makes, after a read: hosted types the read with
# every value written to the local; the port meets the write too late to type the read again, so this driver, which
# types once, refuses by name (the compiler types the program again, pipeline_declared_macro_write).
DECLARED_MACRO_REFUSAL="local 'c' is read as Int32 before a write the port met only while typing widens it to (Int32 | String) (hosted types the reads its declaration reaches with every value written to it), not ported"
"$WORK/exercise$EXE" "$REPO_NATIVE/bench/fixtures/sem_local_declared_macro_write.iyi" --expr > "$WORK/declared_macro.out" 2>&1
declared_macro_err=$(grep "iyi: panic:" "$WORK/declared_macro.out" | head -1 | sed 's/.*iyi: panic: //')
if [ "$declared_macro_err" = "$DECLARED_MACRO_REFUSAL" ]; then
  echo "  bench/fixtures/sem_local_declared_macro_write.iyi: refused by name ($declared_macro_err)"
else
  echo "  bench/fixtures/sem_local_declared_macro_write.iyi: NOT REFUSED BY NAME: ${declared_macro_err:-accepted}"
  status=1
fi

# Each level of sem_expr_declared_chain declares a local its block writes and calls the next level, inside the block
# or with a block of its own, which yields, reads a local of its writer, writes the widening local or reads it, or
# inside a block that reads the widening local; a pass thrown away whose call the next pass typed again with a fresh
# clone doubled the time per level.
# The port types the 20 levels of each chain in milliseconds; 60 seconds leave room for any machine and fail on the
# doubling.
DECLARED_CHAIN_SECONDS=60
# check_declared_chain_time EXE: 1 when EXE does not type sem_expr_declared_chain within the bound.
check_declared_chain_time() {
  local rc=0
  timeout -k 5 "$DECLARED_CHAIN_SECONDS" "$1" "$REPO_NATIVE/bench/fixtures/sem_expr_declared_chain.iyi" --expr > "$WORK/declared_chain.out" 2>&1 || rc=$?
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    echo "decisive: sem_expr_declared_chain.iyi: not typed within ${DECLARED_CHAIN_SECONDS}s"
    return 1
  fi
  return 0
}
if check_declared_chain_time "$WORK/exercise$EXE"; then
  echo "  bench/fixtures/sem_expr_declared_chain.iyi: typed within ${DECLARED_CHAIN_SECONDS}s"
else
  status=1
fi

check_declared_chain_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >"$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: semantic driver did not build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  check_declared_chain_time "$WORK/mut-exercise$EXE"
}

# A build or oracle failure is not a behavioral catch. Each comparison runs even when the
# other could not decide, so one input the mutant dies on does not hide another that tells it apart.
# check_decl_outputs_diverge [SOURCE MESSAGE-ERE]: the refusal compare_all may read as decisive.
check_decl_outputs_diverge() {
  local decl_rc=0 expr_rc=0
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >"$WORK/mut-build.log" 2>&1 ||
     ! "$IYI" build -o "$WORK_NATIVE/mut-declarations$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" >>"$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: semantic driver did not build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  compare_all "$WORK/mut-declarations$EXE" "$WORK/mut-exercise$EXE" "$@" || decl_rc=$?
  [ "$decl_rc" -eq 1 ] && return 1
  compare_expr_all "$WORK/mut-exercise$EXE" || expr_rc=$?
  [ "$expr_rc" -eq 1 ] && return 1
  if [ "$decl_rc" -ne 0 ] || [ "$expr_rc" -ne 0 ]; then
    echo "INVALID MUTANT: semantic oracle or driver failed"
  fi
  return 0
}

check_expr_outputs_diverge() {
  local rc
  if ! "$IYI" build -o "$WORK_NATIVE/mut-exercise$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >"$WORK/mut-build.log" 2>&1; then
    echo "INVALID MUTANT: semantic driver did not build"
    cat "$WORK/mut-build.log"
    return 0
  fi
  if compare_expr_all "$WORK/mut-exercise$EXE"; then
    return 0
  else
    rc=$?
    if [ "$rc" -ne 1 ]; then
      echo "INVALID MUTANT: semantic oracle or driver failed"
      return 0
    fi
    return 1
  fi
}

check_wrong_arity_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-error$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture="$REPO/bench/fixtures/sem_err_wrong_arg_count.iyi"
  local expected actual
  expected=$("$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
  "$WORK/mut-error$EXE" "$(native_path "$fixture")" --expr > "$WORK/mut-error.out" 2>&1
  actual=$(grep "iyi: panic:" "$WORK/mut-error.out" | head -1 | sed 's/.*iyi: panic: //')
  [ -n "$expected" ] && [ -n "$actual" ] || return 0
  [ "$actual" = "$expected" ]
}

# check_err_text_diverge NAME [TEXT]: decisive (1) when the mutant does not refuse bench/fixtures/NAME(.iyi) with TEXT,
# by default hosted's error of the fixture, read as section 4 reads both (expression mode first, then declarations);
# a mutant that accepts the fixture is caught too.
# sem_local_symbol_enum.iyi is accepted by the driver; a mutant that refuses it with the mismatch hosted never gives is caught.
check_symbol_enum_refused() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-symbol-enum$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  "$WORK/mut-symbol-enum$EXE" "$REPO_NATIVE/bench/fixtures/sem_local_symbol_enum.iyi" --expr > "$WORK/mut-symbol-enum.out" 2>&1
  local refused
  refused=$(grep "iyi: panic:" "$WORK/mut-symbol-enum.out" | head -1 | sed 's/.*iyi: panic: //')
  [ -n "$refused" ] || return 0
  echo "decisive: sem_local_symbol_enum: refused with \"$refused\""
  return 1
}

check_err_text_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-error$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture="$REPO/bench/fixtures/${1%.iyi}.iyi"
  local expected="${2:-}" actual
  if [ -z "$expected" ]; then
    expected=$("$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
  fi
  [ -n "$expected" ] || return 0
  "$WORK/mut-error$EXE" "$(native_path "$fixture")" --expr > "$WORK/mut-error.out" 2>&1
  actual=$(grep "iyi: panic:" "$WORK/mut-error.out" | head -1 | sed 's/.*iyi: panic: //')
  if [ -z "$actual" ]; then
    "$WORK/mut-error$EXE" "$(native_path "$fixture")" > "$WORK/mut-error.out" 2>&1
    actual=$(grep "iyi: panic:" "$WORK/mut-error.out" | head -1 | sed 's/.*iyi: panic: //')
  fi
  [ "$actual" = "$expected" ] && return 0
  echo "decisive: ${1%.iyi}: refused with \"${actual:-nothing (accepted)}\", expected \"$expected\""
  return 1
}

# ivarinit_valid_ancestors.iyi is valid for hosted, so a mutant that refuses it with the uninitialized-variable
# sentence is caught (returns 1).
check_ivarinit_valid_refused() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-valid$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local actual
  "$WORK/mut-valid$EXE" "$REPO_NATIVE/bench/fixtures/ivarinit_valid_ancestors.iyi" --expr > "$WORK/mut-valid.out" 2>&1
  actual=$(grep "iyi: panic:" "$WORK/mut-valid.out" | head -1 | sed 's/.*iyi: panic: //')
  case "$actual" in
    "instance variable '@"*"' of "*" was not initialized directly in all of the 'initialize' methods, rendering it nilable. Indirect initialization is not supported."|\
    "instance variable '@"*"' of "*" is already declared as "*|"can't declare instance variables in "*" because "*" extends it")
      echo "decisive: ivarinit_valid_ancestors: refused with \"$actual\", which hosted accepts"
      return 1
      ;;
  esac
  return 0
}

# ivarinit_valid_nilable.iyi is valid for hosted, so a mutant that refuses it with an uninitialized-variable sentence is
# caught (returns 1).
check_ivarinit_nilable_valid_refused() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-nilable$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local actual
  "$WORK/mut-nilable$EXE" "$REPO_NATIVE/bench/fixtures/ivarinit_valid_nilable.iyi" --expr > "$WORK/mut-nilable.out" 2>&1
  actual=$(grep "iyi: panic:" "$WORK/mut-nilable.out" | head -1 | sed 's/.*iyi: panic: //')
  case "$actual" in
    "this 'initialize' doesn't "*|"instance variable "*" was inferred to be Nil"*)
      echo "decisive: ivarinit_valid_nilable: refused with \"$actual\", which hosted accepts"
      return 1
      ;;
  esac
  return 0
}

check_declaration_order_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-order$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture="$REPO/bench/fixtures/sem_declaration_order.iyi"
  "$WORK/declarations_oracle$EXE" "$(native_path "$fixture")" > "$WORK/order-oracle.ast" 2>/dev/null || return 0
  "$WORK/mut-order$EXE" "$(native_path "$fixture")" > "$WORK/order-mutant.ast" 2>/dev/null || return 0
  cmp -s "$WORK/order-oracle.ast" "$WORK/order-mutant.ast"
}

# Every exhaustive-case error fixture is rejected by the mutant with the oracle's error. A
# mutant that accepts one, or rejects it differently, is caught (returns 1).
check_case_in_errors_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-casein$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture expected actual
  for fixture in "$REPO"/bench/fixtures/sem_err_case_in_*.iyi; do
    expected=$("$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
    [ -n "$expected" ] || return 0
    "$WORK/mut-casein$EXE" "$(native_path "$fixture")" --expr > "$WORK/mut-casein.out" 2>&1
    actual=$(grep "iyi: panic:" "$WORK/mut-casein.out" | head -1 | sed 's/.*iyi: panic: //')
    [ "$actual" = "$expected" ] || return 1
  done
  return 0
}

# An enum member's value hosted refuses is refused with the oracle's message: an implicit member that wraps its base
# type (hosted top_level_visitor.cr:2433-2448), counted on past UInt8's 255 (sem_err_enum_overflow) and doubled past it
# in a @[Flags] enum (sem_err_enum_flags_overflow); a member read before it is declared (sem_err_enum_forward_member);
# a call that names no macro (sem_err_enum_member_call). A mutant that accepts one, or words it otherwise, is caught
# (returns 1).
check_enum_errors_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-enumover$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture expected actual
  for fixture in "$REPO"/bench/fixtures/sem_err_enum_*.iyi; do
    expected=$("$WORK/dump_hosted$EXE" "$(native_path "$fixture")" 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
    [ -n "$expected" ] || return 0
    "$WORK/mut-enumover$EXE" "$(native_path "$fixture")" > "$WORK/mut-enumover.out" 2>&1
    actual=$(grep "iyi: panic:" "$WORK/mut-enumover.out" | head -1 | sed 's/.*iyi: panic: //')
    if [ "$actual" != "$expected" ]; then
      echo "decisive: $(basename "$fixture"): expected '$expected', the mutant gave '${actual:-no refusal}'"
      return 1
    fi
  done
  return 0
}

# A macro called through a type's path is refused when it is private (hosted semantic_visitor.cr:2096-2107): written
# `private`, or left unmarked in a module unit, which the unit's own words name (R-2), from inside the unit
# (sem_err_unexported_path_macro) or from a file that imports it (pathmacro_unit/main.iyi). The path may be an alias
# (sem_err_alias_path_macro) and the macro an included module's (sem_err_included_path_macro). The top-level pass
# refuses those statements; a path macro it did not expand, because the type or its macro is declared below the
# statement, the main pass refuses as a macro defined later (hosted semantic_visitor.cr:2117-2122): beside a class
# method of its name (sem_err_late_path_macro), in a reopening after the def (sem_err_reopened_path_macro) or in a
# parent's (sem_err_inherited_late_path_macro). The sem_err_ fixtures are also in section 4. The typing refuses a call
# in a def body (pathmacro_*_in_def, whose hosted dump begins with the "instantiating 'run()'" trace line, so the
# message compared is the one the hosted build prints). path_macro_errors_agree DRIVER: 0 when the driver refuses
# every fixture with the hosted message, 1 when it accepts one or words it otherwise, 2 when hosted accepts one.
path_macro_errors_agree() {
  local fixture expected actual
  for fixture in "$REPO"/bench/fixtures/sem_err_*_path_macro.iyi "$REPO"/bench/fixtures/pathmacro_*_in_def.iyi "$REPO"/bench/fixtures/pathmacro_unit/main.iyi; do
    expected=$("$IYI" build --prelude empty -o "$WORK_NATIVE/pathmacro-hosted$EXE" "$(native_path "$fixture")" 2>&1 | grep -m1 '^Error: ' | sed 's/^Error: //')
    if [ -z "$expected" ]; then
      echo "INVALID: the hosted build accepts $(basename "$fixture")"
      return 2
    fi
    actual=$("$1" "$(native_path "$fixture")" --expr 2>&1 | grep -m1 "iyi: panic:" | sed 's/.*iyi: panic: //')
    if [ "$actual" != "$expected" ]; then
      echo "decisive: $(basename "$fixture"): expected '$expected', the driver gave '${actual:-no refusal}'"
      return 1
    fi
  done
  return 0
}

echo
echo "== 4b. A private macro called through a type's path"
if path_macro_errors_agree "$WORK/exercise$EXE"; then
  echo "  the top-level statements and the call in a def body are refused with the hosted message"
else
  echo "  FAIL: a private macro called through a type's path is not refused as hosted refuses it"
  status=1
fi

# A mutant that accepts a path-macro fixture, or words its error otherwise, is caught (returns 1).
check_path_macro_errors_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-pathmacro$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local rc=0
  path_macro_errors_agree "$WORK/mut-pathmacro$EXE" || rc=$?
  [ "$rc" -eq 1 ] && return 1
  return 0
}

# A receiverless call the scope's macros do not answer (hosted Call#in_macro_target, types.cr:641-667): through a
# virtual metaclass, which has no macros of its own (scopemacro_virtual_metaclass_in_def), and from a class nested in
# the module that declares the macro (scopemacro_nested*_in_def). The call then names no def either, which hosted words
# by how it is written (call_error.cr raise_undefined_method), naming a module's metaclass `M:Module`
# (scopemacro_module_metaclass_in_def). Each call is in a def body, so the hosted dump begins
# with the "instantiating" trace line and the message compared is the one the hosted build prints (as
# path_macro_errors_agree). The control sem_expr_virtual_metaclass_top_macro, a top-level macro through the virtual
# metaclass, is typed by hosted and must be by the driver. scope_macro_errors_agree DRIVER: 0 when the driver refuses
# every fixture with the hosted message and types the control, 1 when it accepts a fixture, words it otherwise or
# refuses the control, 2 when hosted accepts a fixture or refuses the control.
scope_macro_errors_agree() {
  local fixture expected actual
  for fixture in "$REPO"/bench/fixtures/scopemacro_*_in_def.iyi; do
    expected=$("$IYI" build --prelude empty -o "$WORK_NATIVE/scopemacro-hosted$EXE" "$(native_path "$fixture")" 2>&1 | grep -m1 '^Error: ' | sed 's/^Error: //')
    [ -n "$expected" ] || { echo "INVALID: the hosted build accepts $(basename "$fixture")"; return 2; }
    actual=$("$1" "$(native_path "$fixture")" --expr 2>&1 | grep -m1 "iyi: panic:" | sed 's/.*iyi: panic: //')
    if [ "$actual" != "$expected" ]; then
      echo "decisive: $(basename "$fixture"): expected '$expected', the driver gave '${actual:-no refusal}'"
      return 1
    fi
  done
  fixture="$REPO/bench/fixtures/sem_expr_virtual_metaclass_top_macro.iyi"
  "$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr >/dev/null 2>&1 || { echo "INVALID: the oracle refuses $(basename "$fixture")"; return 2; }
  actual=$("$1" "$(native_path "$fixture")" --expr 2>&1 | grep -m1 "iyi: panic:" | sed 's/.*iyi: panic: //')
  if [ -n "$actual" ]; then
    echo "decisive: $(basename "$fixture"): the oracle types it, the driver refused '$actual'"
    return 1
  fi
  return 0
}

if scope_macro_errors_agree "$WORK/exercise$EXE"; then
  echo "  a receiverless macro outside the scope's reach is refused with the hosted message"
else
  echo "  FAIL: a receiverless macro outside the scope's reach is not refused as hosted refuses it"
  status=1
fi

check_scope_macro_errors_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-scopemacro$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local rc=0
  scope_macro_errors_agree "$WORK/mut-scopemacro$EXE" || rc=$?
  [ "$rc" -eq 1 ] && return 1
  return 0
}

# A class under a generic instance reads the instance's type parameters through it (hosted path_lookup.cr 70-93,
# 159-162; method_lookup.cr 93), and its overload refusals say so: `T` is Int32 in the `new` SemGpFixed and
# SemGpRen(Int32) are given and in SemGpBase(T)#put reached through SemGpKid, and the `new` hosted lists for SemGpFixed
# is its own, not Cell's and Reference's besides (types.cr lookup_defs). generic_parent_errors_agree DRIVER: 0 when the
# driver refuses every sem_err_generic_parent fixture with the hosted build's message, 1 when it words one otherwise
# or accepts it, 2 when hosted accepts one.
generic_parent_errors_agree() {
  local fixture expected actual
  for fixture in "$REPO"/bench/fixtures/sem_err_generic_parent_*.iyi; do
    expected=$("$IYI" build --prelude empty -o "$WORK_NATIVE/generic-parent-hosted$EXE" "$(native_path "$fixture")" 2>&1 | grep -m1 '^Error: ' | sed 's/^Error: //')
    [ -n "$expected" ] || { echo "INVALID: the hosted build accepts $(basename "$fixture")"; return 2; }
    actual=$("$1" "$(native_path "$fixture")" --expr 2>&1 | grep -m1 "iyi: panic:" | sed 's/.*iyi: panic: //')
    if [ "$actual" != "$expected" ]; then
      echo "decisive: $(basename "$fixture"): expected '$expected', the driver gave '${actual:-no refusal}'"
      return 1
    fi
  done
  return 0
}

if generic_parent_errors_agree "$WORK/exercise$EXE"; then
  echo "  a call through a class under a generic instance is refused with the hosted message"
else
  echo "  FAIL: a call through a class under a generic instance is not refused as hosted refuses it"
  status=1
fi

check_generic_parent_errors_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-genericparent$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local rc=0
  generic_parent_errors_agree "$WORK/mut-genericparent$EXE" || rc=$?
  [ "$rc" -eq 1 ] && return 1
  return 0
}

# Every abstract-def error fixture is rejected by the mutant with the oracle's error, and the
# accepted control (bench/fixtures/lower_abstract_def_implemented.iyi) is accepted. A mutant
# that accepts an error fixture, rejects one differently, or refuses the control is caught.
check_abstract_def_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-abstract$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture expected actual
  for fixture in "$REPO"/bench/fixtures/sem_err_abstract_def_*.iyi; do
    expected=$("$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
    [ -n "$expected" ] || return 0
    "$WORK/mut-abstract$EXE" "$(native_path "$fixture")" --expr > "$WORK/mut-abstract.out" 2>&1
    actual=$(grep "iyi: panic:" "$WORK/mut-abstract.out" | head -1 | sed 's/.*iyi: panic: //')
    if [ "$actual" != "$expected" ]; then
      echo "decisive: $(basename "$fixture"): expected '$expected', the mutant gave '${actual:-no refusal}'"
      return 1
    fi
  done
  if "$WORK/mut-abstract$EXE" "$REPO_NATIVE/bench/fixtures/lower_abstract_def_implemented.iyi" --expr 2>&1 | grep -q "iyi: panic:"; then
    echo "decisive: the mutant refuses lower_abstract_def_implemented"
    return 1
  fi
  return 0
}

# An exhaustive case in an instantiation typed only under a literal `if false` (where every
# definition probe sits) is checked when live code reaches the instantiation and not before:
# lower_case_exhaustive_restricted is accepted, and the program below, whose live call reaches
# the `g(Char)` the dead branch typed first, is refused as the hosted cleanup refuses it.
cat > "$WORK/case_in_dead_reached.iyi" <<'CASE_IN_DEAD_REACHED'
def g(v : Int32 | Char) : Int32
  case v
  in Int32 then v
  end
end

if false
  g('a')
end
g('b')
CASE_IN_DEAD_REACHED
check_case_in_inert_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-inert$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  if "$WORK/mut-inert$EXE" "$REPO_NATIVE/bench/fixtures/lower_case_exhaustive_restricted.iyi" --expr 2>&1 | grep -q "iyi: panic:"; then
    echo "decisive: the mutant refuses lower_case_exhaustive_restricted"
    return 1
  fi
  if ! "$WORK/mut-inert$EXE" "$WORK_NATIVE/case_in_dead_reached.iyi" --expr 2>&1 | grep -q "iyi: panic: case is not exhaustive"; then
    echo "decisive: the mutant accepts a live call that reaches an unchecked g(Char)"
    return 1
  fi
  return 0
}

# A dead branch's instantiation that reaches another one: the live call that reaches h(Char)
# makes what h(Char) reached live too (make_live follows callees), so g(Char)'s case is
# refused as the hosted cleanup refuses it.
cat > "$WORK/case_in_dead_transitive.iyi" <<'CASE_IN_DEAD_TRANSITIVE'
def g(v : Int32 | Char) : Int32
  case v
  in Int32 then v
  end
end

def h(v : Int32 | Char) : Int32
  g(v)
end

if false
  h('a')
end
h('b')
CASE_IN_DEAD_TRANSITIVE
check_case_in_transitive_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-trans$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  if ! "$WORK/mut-trans$EXE" "$WORK_NATIVE/case_in_dead_transitive.iyi" --expr 2>&1 | grep -q "iyi: panic: case is not exhaustive"; then
    echo "decisive: the mutant accepts a live call whose dead-branch instantiation reaches an unchecked g(Char)"
    return 1
  fi
  return 0
}

# Every branch and tail the hosted cleanup never walks (cleanup_transformer.cr 308-321,
# 2481-2588) leaves its instantiations unchecked: lower_case_exhaustive_dead is accepted.
check_case_in_dead_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-dead$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  if "$WORK/mut-dead$EXE" "$REPO_NATIVE/bench/fixtures/lower_case_exhaustive_dead.iyi" --expr 2>&1 | grep -q "iyi: panic:"; then
    echo "decisive: the mutant refuses lower_case_exhaustive_dead"
    return 1
  fi
  return 0
}

# A superclass's `macro inherited` is expanded by the port (hosted run_hooks): the def it writes implements the
# abstract one, so the class that inherits it is accepted as hosted accepts it, not checked as if the hook wrote nothing.
cat > "$WORK/abstract_def_inherited.iyi" <<'ABSTRACT_DEF_INHERITED'
abstract class Base
  abstract def f : Int32

  macro inherited
    def f : Int32
      1
    end
  end
end

class Leaf < Base
end
ABSTRACT_DEF_INHERITED
check_inherited_hook_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-inherited$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  if "$WORK/mut-inherited$EXE" "$WORK_NATIVE/abstract_def_inherited.iyi" --expr 2>&1 | grep -q "iyi: panic:"; then
    echo "decisive: the mutant refuses a class whose inherited hook writes the abstract def"
    return 1
  fi
  return 0
}

check_super_order_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-super$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture="$REPO/bench/fixtures/sem_expr_super_forward_overload.iyi"
  "$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr > "$WORK/super-oracle.ast" 2>/dev/null || return 0
  "$WORK/exercise$EXE" "$(native_path "$fixture")" --expr > "$WORK/super-baseline.ast" 2>/dev/null || return 0
  cmp -s "$WORK/super-oracle.ast" "$WORK/super-baseline.ast" || return 0
  "$WORK/mut-super$EXE" "$(native_path "$fixture")" --expr > "$WORK/super-mutant.ast" 2>/dev/null || return 0
  grep -Fq 'target_def: choose: String' "$WORK/super-oracle.ast" || return 0
  grep -Fq 'target_def: choose: Int32' "$WORK/super-mutant.ast" || return 0
  cmp -s "$WORK/super-oracle.ast" "$WORK/super-mutant.ast"
}

check_ordinary_order_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-ordinary$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  local fixture="$REPO/bench/fixtures/sem_expr_ordinary_forward_overload.iyi"
  "$WORK/dump_hosted$EXE" "$(native_path "$fixture")" --expr > "$WORK/ordinary-oracle.ast" 2>/dev/null || return 0
  "$WORK/exercise$EXE" "$(native_path "$fixture")" --expr > "$WORK/ordinary-baseline.ast" 2>/dev/null || return 0
  cmp -s "$WORK/ordinary-oracle.ast" "$WORK/ordinary-baseline.ast" || return 0
  "$WORK/mut-ordinary$EXE" "$(native_path "$fixture")" --expr > "$WORK/ordinary-mutant.ast" 2>/dev/null || return 0
  grep -Fq 'target_def: ordinary_choose: String' "$WORK/ordinary-oracle.ast" || return 0
  grep -Fq 'target_def: ordinary_choose: Int32' "$WORK/ordinary-mutant.ast" || return 0
  cmp -s "$WORK/ordinary-oracle.ast" "$WORK/ordinary-mutant.ast"
}

check_ivar_dump_diverge() {
  "$IYI" build -o "$WORK_NATIVE/mut-declarations$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" >/dev/null 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; return 0; }
  "$WORK/mut-declarations$EXE" "$REPO_NATIVE/bench/fixtures/sem_bodies_ivar_read.iyi" > "$WORK/mut-ivar.ast" 2>/dev/null || { echo "INVALID MUTANT: declaration driver failed"; return 0; }
  cmp -s "$WORK/mut-ivar.ast" "$WORK/ivar-oracle.ast"
}

MUTATIONS_RUN=0

prove_mutation_all "struct default superclass switches to Reference" "$SEM" \
  "superclass = node.struct ? @program.struct_type : @program.reference_type" \
  "superclass = @program.reference_type" \
  -- check_decl_outputs_diverge src/compiler/semantic/top_level.iyi "^can't make struct '[^']*' inherit class 'Reference'\$" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "enum members start numbering at one instead of zero" "$SEM" \
  "value = MathValue.new(@enum_flags ? 1_u128 : 0_u128, kind)" \
  "value = MathValue.new(@enum_flags ? 1_u128 : 1_u128, kind)" \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an implicit enum member wraps past its base type" "$SEM" \
  "      wrapped = MathInterpreter.compare(value, previous) <= 0" \
  "      wrapped = false" \
  -- check_enum_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an implicit @[Flags] member doubles past its base type" "$SEM" \
  "      wrapped = MathInterpreter.compare(value, previous) != (previous.negative? ? -1 : 1)" \
  "      wrapped = false" \
  -- check_enum_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a member read before it is declared is an invalid constant value" "$SEM" \
  "    return MathError.new(\"undefined constant #{path.to_s}\") if target.nil?" \
  "    nil" \
  -- check_enum_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a member's call that names no macro stays a port refusal" "$REPO/src/compiler/semantic/math_interpreter.iyi" \
  "    return result if looked.nil?" \
  "    return result" \
  -- check_enum_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A @[Flags] member after an explicit zero counts on in Int32 (hosted top_level_visitor.cr:2437-2438): an Int64 enum's
# 32nd member after `Z = 0` overflows (sem_err_enum_flags_zero_overflow), and a UInt8 enum's I is 256, a literal the
# base type cannot hold, refused when All reads it back (sem_err_enum_flags_zero_literal).
prove_mutation "a @[Flags] member after a zero counts on in the base type" "$SEM" \
  "      return MathValue.new(1_u128, NumberKind::I32) if previous.zero?" \
  "      return MathValue.new(1_u128, kind) if previous.zero?" \
  -- check_enum_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a member literal its base type cannot hold is left out of All" "$SEM" \
  "          raise(parsed.as(MathError).message) if parsed.is_a?(MathError)" \
  "          next if parsed.is_a?(MathError)" \
  -- check_enum_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A receiverless macro through a virtual metaclass: only the program's macros answer it (hosted Call#in_macro_target).
# The first mutant looks in the base type's metaclass and accepts scopemacro_virtual_metaclass_in_def; the second
# finds no top-level macro and refuses the control sem_expr_virtual_metaclass_top_macro, which hosted types.
prove_mutation "a virtual metaclass scope finds its base type's macros" "$SEM_MAIN" \
  "        a_macro = @program.lookup_call_macro?(node)" \
  "        a_macro = lookup_type.as(VirtualMetaclassType).instance_type.base_type.as(ModuleType).metaclass.as(ModuleType).lookup_call_macro?(node)" \
  -- check_scope_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a virtual metaclass scope finds no top-level macro" "$SEM_MAIN" \
  "        a_macro = @program.lookup_call_macro?(node)" \
  "        a_macro = nil" \
  -- check_scope_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A receiverless call that names no def is worded by how it is written (scopemacro_nested*_in_def): the mutant gives
# the overload text instead.
prove_mutation "a receiverless call that names no def is worded as an overload mismatch" "$SEM_MAIN" \
  $'    if candidates.empty?\n      refuse_call(call_node, told_undefined(call_node, name, rec_type, args.size, undefined_receiverless(' \
  $'    if false\n      refuse_call(call_node, told_undefined(call_node, name, rec_type, args.size, undefined_receiverless(' \
  -- check_scope_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The failure names the base type's metaclass, as hosted's virtual lookup reports it (scopemacro_virtual_metaclass_in_def:
# "for User.class"); the mutant names the virtual instance type.
prove_mutation "a virtual metaclass's uncovered call names the virtual instance type" "$SEM_MAIN" \
  "      refuse_uncovered(node, metaclass ? lookup_base : receiver, node.name, node.args)" \
  "      refuse_uncovered(node, receiver, node.name, node.args)" \
  -- check_scope_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# An "undefined …" refusal names a module's metaclass as hosted does, "M:Module" (scopemacro_module_metaclass_in_def,
# MetaclassType#full_name); the mutant names it "M.class", as a class's metaclass is named.
prove_mutation "an undefined call in a module's class method names the metaclass M.class" "$SEM" \
  '    composed_name("", @instance_type.to_s, module_metaclass? ? ":Module" : ".class")' \
  '    composed_name("", @instance_type.to_s, ".class")' \
  -- check_scope_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A class under a generic instance (sem_err_generic_parent_*). The first mutant leaves a non-generic class under the
# bare generic, whose `T` stays unbound ("to be T"); the second reads `U` of `SemGpCell(U)` unsolved in
# SemGpRen(Int32); the third reads SemGpBase(T)#put's `x : T` without SemGpKid's instance of SemGpBase; the fourth
# lists Reference's argless `new` beside the one SemGpFixed was given ("expected 0..1").
prove_mutation "a non-generic class under a generic instance keeps the bare generic as its superclass" "$SEM" \
  "      if node.superclass.is_a?(Generic) && @program.merge_hook.nil?" \
  "      if type.is_a?(GenericClassType) && node.superclass.is_a?(Generic) && @program.merge_hook.nil?" \
  -- check_generic_parent_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a generic parent's type parameter is not solved in the subclass's instance" "$REPO/src/compiler/semantic/restrictions.iyi" \
  "    if found.is_a?(TypeParameterType) && binding.is_a?(GenericInstanceType)" \
  "    if false" \
  -- check_generic_parent_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an overload refusal reads an inherited generic def's restriction unbound" "$SEM_MAIN" \
  "      inherited = ArgRestriction.defining_instance(owner, receiver)" \
  "      inherited = nil" \
  -- check_generic_parent_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a new found on a class is looked up in its parents too" "$SEM_MAIN" \
  "      return if initializer && !result.empty?" \
  "      nil" \
  -- check_generic_parent_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# SemGpMakeKid.new(3): the metaclass walk goes on past SemGpMake's `self.new(a, b)` to SemGpMakeBase's initialize,
# and the call is accepted where hosted refuses it.
prove_mutation "a new is looked up above the first parent metaclass that defines one" "$SEM_MAIN" \
  "        break if is_new && parent.is_a?(ModuleType) && MethodLookup.own_defs(parent.as(ModuleType), name)" \
  "        nil" \
  -- check_generic_parent_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The refusal of SemGpMakeKid.new(3) lists SemGpMakeBase's `new` beside SemGpMake's ("expected 1..2").
prove_mutation "an overload refusal lists a new from above the first parent that defines one" "$SEM_MAIN" \
  "        break if initializer && result.size > before" \
  "        nil" \
  -- check_generic_parent_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A target def's body is dumped as hosted's cleanup leaves it (sem_expr_virtual_metaclass_top_macro: `topm` in `own`
# is the NumberLiteral 70); the mutant dumps the macro call as written.
prove_mutation "a target def's body is dumped without the cleanup" "$SEM_MAIN" \
  "        dump_typed_node(CleanupTransformer.new.transform(body), visitor, sb, \"#{indent}    \")" \
  "        dump_typed_node(body, visitor, sb, \"#{indent}    \")" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A member's folded value is kept in the base type (sem_enum_wide_values): read back as an Int64, the @[Flags] enum's
# B, which doubles A (4611686018427387904) to 9223372036854775808, wraps negative and is refused as an overflow.
prove_mutation "an enum member's value is kept as an Int64" "$SEM" \
  "    folded.as(MathValue)" \
  "    MathInterpreter.wrap(folded.as(MathValue).bits, NumberKind::I64)" \
  -- check_decl_outputs_diverge src/compiler/semantic/top_level.iyi '^value of enum member [A-Za-z0-9_]+ would overflow the base type [A-Za-z0-9]+$' || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

ivar_fixture="$REPO/bench/fixtures/sem_bodies_ivar_read.iyi"
if "$WORK/declarations_oracle$EXE" "$(native_path "$ivar_fixture")" > "$WORK/ivar-oracle.ast" &&
   "$WORK/declarations_port$EXE" "$(native_path "$ivar_fixture")" > "$WORK/ivar-port.ast" &&
   cmp -s "$WORK/ivar-oracle.ast" "$WORK/ivar-port.ast" &&
   grep -q 'Ivar: ' "$WORK/ivar-oracle.ast"; then
  prove_mutation "declared instance variable is omitted from the dump" "$SEM" \
    '      io << indent << "  Ivar: " << t.full_name << "#" << ivar_name << "\n"' \
    '      nil' \
    -- check_ivar_dump_diverge || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
else
  echo "  NOT RUN: instance variable baseline differs or has no ivar"
  status=1
fi

prove_mutation "trait supertrait self-requirement check is bypassed" "$SEM" \
  "if st == type" \
  "if false && st == type" \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The mutated text is the alias visit's own test. The bare `if ex = existing` is first
# written where a class is reopened: bypassed there, the prelude's `Tuple` is declared
# again as a new type and its impl is refused, so the mutant died before any fixture
# told it apart.
prove_mutation "alias redefinition rejection is bypassed" "$SEM" \
  $'    if ex = existing\n      if ex.is_a?(AliasType)\n        raise("alias' \
  $'    if false && (ex = existing)\n      if ex.is_a?(AliasType)\n        raise("alias' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "method visibility defaults to private instead of public" "$SEM" \
  "node.visibility = Visibility::Public" \
  "node.visibility = Visibility::Private" \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "predefined Nil built as a plain class instead of NilType" "$SEM" \
  "nil_t = NilType.new(self, self, \"Nil\", val)" \
  "nil_t = NonGenericClassType.new(self, self, \"Nil\", val)" \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "predefined struct Symbol is marked as class instead of struct" "$SEM" \
  "sym_t.struct = true" \
  "sym_t.struct = false" \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "predefined Proc type registration is bypassed" "$SEM" \
  '@types["Proc"] = proc_t' \
  '# @types["Proc"] = proc_t' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an impl for a generic target is accepted without forall" "$SEM" \
  '      if message = check_generic_impl_without_forall(node)' \
  '      if message = (node.type_vars ? check_generic_impl_without_forall(node) : nil)' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a second impl of a trait with associated types is accepted" "$SEM" \
  '    return nil unless implements_trait_instance?(target, generic, Set(UInt64).new)' \
  '    return nil' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an impl that leaves an associated type unanswered is accepted" "$SEM" \
  '    declared.each { |name| missing << name unless given.includes?(name) }' \
  '    declared.each { |name| missing << name unless true }' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an impl in a module that defines neither the trait nor the type is accepted" "$SEM" \
  '    return nil if impl_inside_module?(trait_module) || impl_inside_module?(target_module)' \
  '    return nil' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an impl that leaves a required method unwritten is accepted" "$SEM" \
  '      missing << "#{prefix}#{name}" if found.empty?' \
  '      missing << "#{prefix}#{name}" if false' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an impl is accepted without the impl of its trait's supertrait" "$SEM" \
  '      missing << impl_type_label(supertrait) unless impl_implements?(target, supertrait)' \
  '      missing << impl_type_label(supertrait) if false' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a second impl's method replaces the one another impl wrote" "$SEM" \
  '    return nil if mine.nil? || theirs.nil?' \
  '    return nil' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a second trait's default takes the place of the first one's" "$SEM" \
  '    return nil unless incoming_type.is_a?(ModuleType)' \
  '    return nil' \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "union type resolution in lookup_type_node is bypassed" "$SEM" \
  "type_merge(types)" \
  "types.first" \
  -- check_decl_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "literal I32 kind defaults to int64" "$SEM_MAIN" \
  "when NumberKind::I32  then @program.int32_type" \
  "when NumberKind::I32  then @program.types[\"Int64\"]" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "variable assignment does not register in local scope" "$SEM_MAIN" \
  "@vars[v.name] = val_type" \
  "# @vars[v.name] = val_type" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "if branch typing bypasses else branch merge" "$SEM_MAIN" \
  "merged = merge_flow(then_type, else_type)" \
  "merged = then_type" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "method call resolution returns nil instead of method return type" "$SEM_MAIN" \
  "ret_type = call_result(node, body_ret)" \
  "ret_type = @program.nil_type" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "while loop condition type analysis is bypassed" "$SEM_MAIN" \
  "node.cond.accept(self)
      @needs_type_filters = @needs_type_filters - 1
      cond_type_filters = @type_filters" \
  "@needs_type_filters = @needs_type_filters - 1
      cond_type_filters = @type_filters" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "instance variable lookup returns nil instead of inferred type" "$SEM_MAIN" \
  "if ivar = target_type.as(ModuleType).lookup_instance_var?(node.name)
        check_initialize_read(node, ivar, target_type)
        set_type(node, ivar.type)" \
  "if ivar = target_type.as(ModuleType).lookup_instance_var?(node.name)
        check_initialize_read(node, ivar, target_type)
        set_type(node, @program.nil_type)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "class variable non-nilable initializer check is bypassed" "$SEM_MAIN" \
  "if (cvar.initializer.nil? || @program.nested_only_class_vars.includes?(\"#{cls.full_name} #{cvar.name}\")) && !cvar.type.nilable?" \
  "if false && (cvar.initializer.nil? || @program.nested_only_class_vars.includes?(\"#{cls.full_name} #{cvar.name}\"))" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_cvar_uninferable: no hosted guess reads the class variable's value (a class method whose body ends in a
# class variable read), so hosted refuses it, "can't infer the type of class variable".
prove_mutation "a class variable no guess reads is declared from its value's type" "$SEM_MAIN" \
  "          if @program.uninferable_class_vars.includes?(\"#{mod_type.full_name} #{cvar_node.name}\")" \
  "          if false && @program.uninferable_class_vars.includes?(\"#{mod_type.full_name} #{cvar_node.name}\")" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_cvar_subclass_assign: a subclass's guessed class variable whose type does not implement the superclass's
# is refused as hosted's check_class_var_errors, "already defined as Int32 in Base".
prove_mutation "a subclass's class variable of another type than its superclass's is accepted" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      check_class_var_ancestors(og.owner, name, var, false)" \
  "      nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_cvar_nearest_ancestor: the refusal names the nearest ancestor that has the variable, Mid, which holds its
# own copy of Base's in hosted, not Base that declares it.
prove_mutation "a class variable's refusal names the ancestor that declares it, not the nearest one" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    ancestor_var = inherited_class_var?(ancestor, name)" \
  "    ancestor_var = ancestor.class_vars[name]?" \
  -- check_err_text_diverge sem_err_cvar_nearest_ancestor || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_cvar_subclass_declared: a declared subclass class variable is checked against its ancestors too.
prove_mutation "a declared subclass class variable of another type than its superclass's is accepted" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      check_class_var_ancestors(dc.owner, dc.name, var, true)" \
  "      nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_cvar_imported_subclass: an imported file's declared class variables, declared when the main pass starts,
# are checked against their ancestors there.
prove_mutation "an imported file's declared class variables are not checked against their ancestors" "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "      check_class_var_ancestors(dc.owner, dc.name, dc.owner.class_vars[dc.name], true)" \
  "      nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_cvar_subclass_declared_wider: a declared class variable keeps its written type, Int32, where the
# superclass's Int32? would widen it.
prove_mutation "a declared class variable takes its ancestor's wider type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      if declared && !ancestor_var.type.implements?(written)" \
  "      if false" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_ivar_uninitialized_*: an explicit `@x : T` whose T is not nilable, in a class no `initialize` of its own or of
# an ancestor assigns and nothing in a body does, is refused as hosted's declare_meta_type_var (check_nilable),
# "was not initialized directly in all of the 'initialize' methods".
prove_mutation "an explicit instance variable no initialize assigns is accepted" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "  check_uninitialized_explicit(owners, pending_by_owner)" \
  "  nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_ivar_uninitialized_module: a module's declaration is checked in each class that includes it.
prove_mutation "a module's explicit instance variable is not checked in the classes that include it" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      check_declared_initialized(owners, including, name, copy)" \
  "      nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_ivar_uninitialized_transitive: through the modules that include it, too.
prove_mutation "a module's explicit instance variable reaches only the classes that include it directly" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      check_declared_initialized(owners, including, name, copy)" \
  "      check_declared_initialized(owners, including, name, copy) if including.owner.is_a?(ClassType)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_ivar_uninitialized_generic_module: the instance of a generic module an includer names is the one it includes.
prove_mutation "the includers of a generic module are not checked" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      next unless holder.object_id == og.owner.object_id" \
  "      next unless parent.object_id == og.owner.object_id" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the uninitialized instance variable refusal words hosted's sentence otherwise" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "rendering it nilable. Indirect initialization is not supported." \
  "rendering it nilable." \
  -- check_err_text_diverge sem_err_ivar_uninitialized_struct || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_ivar_nilable_*: an `initialize` that leaves a variable unassigned that another initializer, the class or an
# ancestor gives a value (hosted check_nilable_instance_vars), and the variable only ever assigned nil.
INST="$REPO/src/compiler/semantic/instance_vars.iyi"
prove_mutation "an initialize that leaves out what the first ancestor assigns is not refused" "$INST" \
  "        next if info.delegates? || info.macro_def
        ancestor_names.each do |name|" \
  "        next if true
        ancestor_names.each do |name|" \
  -- check_err_text_diverge sem_err_ivar_nilable_superclass || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an initialize that leaves out what another one assigns is not refused" "$INST" \
  "        unless info.ivars.includes?(name)
          og.nilable_infos[name] = info
          break" \
  "        unless true
          og.nilable_infos[name] = info
          break" \
  -- check_err_text_diverge sem_err_ivar_nilable_overload || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a declared variable no initialize assigns is left out of the checked names" "$INST" \
  "    declared.each do |name|
      names << name unless names.includes?(name)
    end
    names.each do |name|" \
  "    names.each do |name|" \
  -- check_err_text_diverge sem_err_ivar_nilable_declared || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an assignment after self was used still counts for the initialize" "$INST" \
  "    if !@found_self && (info = @initialize_info)" \
  "    if (info = @initialize_info)" \
  -- check_err_text_diverge sem_err_ivar_nilable_self_passed || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a def a later def calls previous_def of is dropped from the initializers" "$INST" \
  "    if (replacement = node.next) && !replacement.calls_previous_def?" \
  "    if (replacement = node.next)" \
  -- check_err_text_diverge sem_err_ivar_nilable_previous_def || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a def a later def replaced still counts among the initializers" "$INST" \
  "    if (replacement = node.next) && !replacement.calls_previous_def?" \
  "    if false && (replacement = node.next) && !replacement.calls_previous_def?" \
  -- check_ivarinit_nilable_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an initialize that calls another initialize is not taken to assign what it does not" "$INST" \
  "        next if d && d.calls_initialize?" \
  "        next if false" \
  -- check_ivarinit_nilable_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the variables a runtime type carries are taken as the program's declarations" "$INST" \
  "    program.declared_ivars.each do |di|
      declared << di.name if di.owner.object_id == og.owner.object_id && !declared.includes?(di.name)
    end" \
  "    og.owner.instance_vars.each_key { |name| declared << name unless declared.includes?(name) }" \
  -- check_ivarinit_nilable_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the variable an initialize parameter makes is a written declaration of the owner" "$INST" \
  "      next if pi.virtual && !pi.explicit
      declared << pi.name" \
  "      declared << pi.name" \
  -- check_ivarinit_nilable_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an ancestor that is a generic's instance is named without its arguments" "$INST" \
  "        label = holder_label(og.owner, holder.as(ModuleType))" \
  "        label = holder.as(ModuleType).full_name" \
  -- check_err_text_diverge sem_err_ivar_nilable_generic_superclass || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the setter sentence is worded otherwise" "$INST" \
  "calls a setter, and does not assign the field, so this 'initialize' leaves" \
  "calls a setter, and does not assign the field, so this 'initialize' keeps" \
  -- check_err_text_diverge sem_err_ivar_nilable_self_setter || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a variable only ever assigned nil is accepted" "$INST" \
  "      raise_at_place(guess.location, \"instance variable #{name} of #{og.owner} was inferred to be Nil, but Nil alone provides no information\")" \
  "      next" \
  -- check_err_text_diverge sem_err_ivar_nil_only || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a struct's initializers are not checked" "$INST" \
  "  hosted_owner_order(owners).each do |og|
    og.nilable_infos.each do |name, info|" \
  "  hosted_owner_order(owners).each do |og|
    next if og.owner.struct?
    og.nilable_infos.each do |name, info|" \
  -- check_err_text_diverge sem_err_ivar_nilable_struct || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The refusals are made in the order hosted reaches them: modules first, then by depth, then by name, and before the
# class variable check.
prove_mutation "owners of one depth are declared in the order of the file, not of their names" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      a_name < b_name ? -1 : (b_name < a_name ? 1 : 0)" \
  "        0" \
  -- check_err_text_diverge sem_err_ivar_uninitialized_order_name || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module's copy is declared with the classes, not before them" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    if a_depth != b_depth" \
  "    if false" \
  -- check_err_text_diverge sem_err_ivar_uninitialized_order_module || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the class variable check comes before the declarations of instance variables" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "  compute_all_nonnil(program, owners, pending_by_owner)" \
  "  check_class_var_conflicts(program, owners)
  compute_all_nonnil(program, owners, pending_by_owner)" \
  -- check_err_text_diverge sem_err_ivar_uninitialized_before_cvar || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_err_ivar_redeclared_*: a class's own declaration replaces the copy it has of an included module's (hosted
# process_owner_instance_var_declaration), so it is checked as the class's own; one a superclass holds is accepted only
# with the same type, and the nearest superclass that holds it is named. sem_err_ivar_extended_*: a module a class extends
# (or that a module it extends includes) declares nothing.
prove_mutation "a class's explicit declaration over an included module's is not declared" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "            next unless explicit_pass && own_class" \
  "            next" \
  -- check_err_text_diverge sem_err_ivar_redeclared_module_nilable || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a class's declaration over a module's, included through another module, is compared as a superclass's" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    vars = parent.is_a?(ModuleType) ? parent.as(ModuleType).all_instance_vars : parent.all_instance_vars?" \
  "    vars = parent.is_a?(ModuleType) ? parent.as(ModuleType).instance_vars : parent.all_instance_vars?" \
  -- check_err_text_diverge sem_err_ivar_redeclared_module_transitive || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a class's declaration over a generic module's instance is compared as a superclass's" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    vars = parent.is_a?(ModuleType) ? parent.as(ModuleType).all_instance_vars : parent.all_instance_vars?" \
  "    vars = parent.is_a?(ModuleType) ? parent.as(ModuleType).all_instance_vars : nil" \
  -- check_err_text_diverge sem_err_ivar_redeclared_generic_module || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a subclass may redeclare a superclass's variable with another type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "  if existing.type.object_id == declared.object_id || existing.type.to_s == declared.to_s" \
  "  return nil
  if existing.type.object_id == declared.object_id || existing.type.to_s == declared.to_s" \
  -- check_err_text_diverge sem_err_ivar_redeclared_superclass || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a subclass may not redeclare a superclass's variable with the same type" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "  if existing.type.object_id == declared.object_id || existing.type.to_s == declared.to_s" \
  "  if false" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the superclass a redeclaration is refused against is the nearest that holds the variable" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    break if holds.instance_vars.has_key?(name) || includes_declaration?(holds, name)" \
  "    break if false" \
  -- check_err_text_diverge sem_err_ivar_redeclared_superclass || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a superclass holds the variable its included modules declare" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    break if holds.instance_vars.has_key?(name) || includes_declaration?(holds, name)" \
  "    break if holds.instance_vars.has_key?(name)" \
  -- check_err_text_diverge sem_err_ivar_redeclared_superclass_module || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module a class extends may declare instance variables" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      return candidate if holds_parent?(meta.as(ModuleType), mod)" \
  "      nil" \
  -- check_err_text_diverge sem_err_ivar_extended_module || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module included by a module a class extends may declare instance variables" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      if found = extending_type(owners, candidate, seen)" \
  "      if found = (false ? extending_type(owners, candidate, seen) : nil)" \
  -- check_err_text_diverge sem_err_ivar_extended_module_transitive || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module a class only includes is refused as extended" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      return candidate if holds_parent?(meta.as(ModuleType), mod)" \
  "      return candidate if holds_parent?(candidate, mod)" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A superclass that holds the name through a module the subclass includes too; a module's copy against what the
# superclass holds. (An instance of a generic superclass exists only in the typed pipeline, so selfhost_default_values
# checks it.)
prove_mutation "a subclass's declaration is a copy replacement when a superclass holds the module's variable too" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "            inherited = found if !includes_declaration?(og.owner, pi.name) || superclass_holds?(og.owner, pi.name)" \
  "            inherited = found unless includes_declaration?(og.owner, pi.name)" \
  -- check_err_text_diverge sem_err_ivar_redeclared_superclass_included || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module's copy is not compared with what a superclass declares" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      check_module_copies(program, og.owner) if og.owner.is_a?(NonGenericClassType)" \
  "      nil" \
  -- check_err_text_diverge sem_err_ivar_module_copy_superclass || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module's copy is not compared with what a superclass guesses" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "      check_module_copies(program, og.owner) if og.owner.is_a?(NonGenericClassType)" \
  "      nil" \
  -- check_err_text_diverge sem_err_ivar_module_copy_guessed || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_ivar_explicit_initialized: what hosted's nilable_instance_var? lets through.
UNINITIALIZED_IVAR_REFUSAL="^instance variable '@[a-z]+' of [A-Za-z]+ was not initialized directly in all of the 'initialize' methods, rendering it nilable\. Indirect initialization is not supported\.\$"
prove_mutation "an explicit instance variable of a nilable type is refused as uninitialized" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    return nil if type.nilable?" \
  "    nil" \
  -- check_decl_outputs_diverge src/compiler/semantic/instance_vars.iyi "$UNINITIALIZED_IVAR_REFUSAL" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module's own declaration is refused as uninitialized" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "  class_like = og.owner.is_a?(NonGenericClassType) || og.owner.is_a?(GenericClassType)" \
  "  class_like = true" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# ivarinit_valid_ancestors: the ancestors hosted reaches, an included module (a generic one's instance too) before the
# superclass, give a class its `initialize` and its body values, and its first ancestor's non-nilable names.
prove_mutation "an initialize of an included module is not seen by the class that includes it" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "        return inherited.init_infos" \
  "        return nil" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a generic module an ancestor is included as is not read as its generic" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    if holder.is_a?(GenericInstanceType)" \
  "    if false && holder.is_a?(GenericInstanceType)" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a value an included module's body gives the variable does not initialize it" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    ancestor_holders(t.as(ModuleType), [] of ModuleType).each do |holder|" \
  "    ([] of ModuleType).each do |holder|" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a class takes no non-nilable names from its first ancestor" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    holders = ancestor_holders(og.owner, [] of ModuleType)" \
  "    holders = [] of ModuleType" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a generic module's variable keeps the module's type in the including class" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "        copy = TypeQueries.replace_type_parameters(type, instance.type_vars)" \
  "        copy = type" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an owner whose initializers are macro defs is not assumed to assign everything" "$REPO/src/compiler/semantic/instance_vars.iyi" \
  "    og.macro_def = infos.all? { |info| info.macro_def }" \
  "    og.macro_def = false" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation_all "the body of a class or module that is one inline macro site loses its expansion" "$REPO/src/compiler/semantic/top_level.iyi" \
  "      body = Expressions.new([body] of ASTNode)" \
  "      nil" \
  -- check_ivarinit_valid_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "recursive struct check cycle detection is bypassed" "$SEM_REC" \
  "    refuse(target) if target.object_id == current.object_id" \
  "    refuse(target) if false" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "wrong arity is reported as a type mismatch" "$SEM_MAIN" \
  '      if wrong = CallError.wrong_number_for(method_name, args.size, compatible, candidates.size)' \
  '      if wrong = (args.size < 0 ? CallError.wrong_number_for(method_name, args.size, compatible, candidates.size) : nil)' \
  -- check_wrong_arity_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "declaration overload order ignores strictness" "$SEM" \
  '        break unless DeclarationOrder.stricter?(l[at], a_def, self)' \
  $'        unless DeclarationOrder.stricter?(l[at], a_def, self)\n          at += 1\n          next\n        end' \
  -- check_declaration_order_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "super lookup re-ranks declaration-ordered overloads" "$SEM_MAIN" \
  '      selected = exact_matches.first' \
  '      selected = exact_matches.first
      exact_matches.each do |candidate|
        next if candidate.args.empty? || selected.args.empty?
        candidate_restriction = candidate.args[0].restriction
        selected_restriction = selected.args[0].restriction
        if candidate_restriction && selected_restriction
          candidate_type = restriction_type(candidate_restriction, rec_type)
          selected_type = restriction_type(selected_restriction, rec_type)
          if candidate_type && selected_type && candidate_type != selected_type && candidate_type.subtype_of?(selected_type)
            selected = candidate
          end
        end
      end' \
  -- check_super_order_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "ordinary lookup re-ranks declaration-ordered overloads" "$SEM_MAIN" \
  '      ordered = defs.as(Array(Def))' \
  '      ordered = [] of Def
      defs.as(Array(Def)).each do |candidate|
        at = 0
        while at < ordered.size
          other = ordered[at]
          unless candidate.args.empty? || other.args.empty?
            candidate_restriction = candidate.args.last.restriction
            other_restriction = other.args.last.restriction
            if candidate_restriction && other_restriction
              candidate_type = restriction_type(candidate_restriction, owner)
              other_type = restriction_type(other_restriction, owner)
              if candidate_type && other_type && candidate_type != other_type && candidate_type.subtype_of?(other_type)
                break
              end
            end
          end
          at += 1
        end
        ordered.insert(at, candidate)
      end' \
  -- check_ordinary_order_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "union receiver multiple dispatch bypasses return type merge" "$SEM_MAIN" \
  "merged_ret = @program.type_merge(ret_types)" \
  "merged_ret = ret_types.first" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "closure variable mutation propagation into enclosing scope is bypassed" "$SEM_MAIN" \
  "old_vars[k] = @program.type_merge(old_v, new_v)" \
  "# old_vars[k] = @program.type_merge(old_v, new_v)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "macro expansion in semantic traversal is bypassed" "$SEM_MAIN" \
  "if expand_macro(node)" \
  "if false && expand_macro(node)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a macro site in a nested body forgets the locals typed before it" "$SEM_MAIN" \
  "    @vars.keys.each { |name| names << name unless names.includes?(name) }" \
  "    nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an exhaustive case is not checked" "$SEM_MAIN" \
  "    check_exhaustive_case(node) if node.exhaustive" \
  "    nil" \
  -- check_case_in_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a nested exhaustive case is expanded with its parent and never checked" "$SEM_MAIN" \
  "        @literal_expander.root = node" \
  "        @literal_expander.root = nil" \
  -- check_case_in_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

echo "== Exhaustive case in a dead branch, and the reach of live code, against the hosted cleanup"
if "$WORK/dump_hosted$EXE" "$WORK_NATIVE/case_in_dead_reached.iyi" --expr 2>&1 | grep -q "^ERROR:" &&
   ! "$WORK/dump_hosted$EXE" "$REPO_NATIVE/bench/fixtures/lower_case_exhaustive_restricted.iyi" --expr 2>&1 | grep -q "^ERROR: instantiating\|^ERROR: case"; then
  if check_case_in_inert_diverge >/dev/null; then
    echo "  the dead branch's g(Char) waits for live code, and the live call refuses it, as hosted"
  else
    echo "  FAIL: the unmutated driver checks a dead branch's case, or misses the live one"
    status=1
  fi
else
  echo "  FAIL: the hosted oracle does not refuse case_in_dead_reached or refuses lower_case_exhaustive_restricted"
  status=1
fi

prove_mutation "an instantiation first typed in a dead branch has its case checked at once" "$SEM_MAIN" \
  "    return unless @inert_depth > 0 || caller_inert" \
  "    return" \
  -- check_case_in_inert_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "live code that reaches a dead branch's instantiation does not check it" "$SEM_MAIN" \
  $'    make_live(definition)\n  end' \
  $'    nil\n  end' \
  -- check_case_in_inert_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the abstract def check is skipped" "$SEM_ABS" \
  "  AbstractDefChecker.new(program).run" \
  "  nil" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an implementation with more required parameters than the abstract def answers it" "$SEM" \
  "        return 0 if a2.nil? || a2.default_value || i2 == m2.splat_index" \
  "        return 0 if !a2.nil? && (a2.default_value || i2 == m2.splat_index)" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an implementation's restriction is not compared with the abstract def's" "$SEM" \
  "    impl_term_implements(rt2, rt1)" \
  "    1" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

echo "== Dead code the hosted cleanup skips, the reach of live code through callees, and the inherited hook"
if "$WORK/dump_hosted$EXE" "$WORK_NATIVE/case_in_dead_transitive.iyi" --expr 2>&1 | grep -q "^ERROR:" &&
   ! "$WORK/dump_hosted$EXE" "$WORK_NATIVE/abstract_def_inherited.iyi" --expr 2>&1 | grep -q "^ERROR:"; then
  if check_case_in_transitive_diverge >/dev/null && check_case_in_dead_diverge >/dev/null && check_inherited_hook_diverge >/dev/null; then
    echo "  the transitive g(Char) is refused, lower_case_exhaustive_dead is accepted, and the inherited hook's def is read"
  else
    echo "  FAIL: the unmutated driver misses the transitive case, refuses lower_case_exhaustive_dead, or checks the inherited hook's class"
    status=1
  fi
else
  echo "  FAIL: the hosted oracle accepts case_in_dead_transitive or refuses abstract_def_inherited"
  status=1
fi

prove_mutation "a module extended by a class is not one its metaclass implements" "$SEM_ABS" \
  "        index_parents(meta.as(ModuleType))" \
  "        nil" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "return types spelled alike pass whatever they name" "$SEM_ABS" \
  "    unless return_type.as(Type).implements?(base_type)" \
  "    unless return_node.to_s == base_node.to_s || return_type.as(Type).implements?(base_type)" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a generic base's bound return type is not compared" "$SEM_ABS" \
  "      base_type = looked.as(Type)" \
  "      return nil" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an abstract def's unresolved return type is let through" "$SEM_ABS" \
  "      raise_at base_node, \"can't resolve return type #{base_node}\" if base_free.nil?" \
  "      return nil" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# lower_abstract_def_implemented answers `map(x : U) : U forall U` with `map(x : V) : V forall V` (hosted
# iyi_free_var_stand_ins gives V the requirement's stand-in) and `items : Crate(Elem)` with `Crate(T)` in a generic
# impl target (hosted ReplacePathWithTypeVar types Elem as Rack's T inside the generic); sem_err_abstract_def_return_forall
# answers it with Int32, which hosted refuses.
prove_mutation "an implementation's free variable stands in for itself, not for the requirement's at the same place" "$SEM_ABS" \
  "          vars[name.as(String)] = base_var.as(Type) unless vars.has_key?(name.as(String))" \
  "          nil" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a generic return type that names a bound parameter is written back instead of instantiated" "$SEM_ABS" \
  "    if node.is_a?(Generic) && names_written?(node, replaced_names)" \
  "    if false" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A free variable's stand-in is compared by identity: a type parameter is no class of its name (Type#==). An implementation's own
# U beside the requirement's U (abstract_free_var_impl_shared) is refused by name where the port keeps no identity of its own
# for two stand-ins; a requirement's U beside a class U is hosted's: accepted when the class is not what the implementation
# answers (abstract_free_var_base_shared), refused with hosted's sentence when it is (abstract_free_var_base_class_return).
FREE_VAR_SHARED="whose name another type shares (hosted AbstractDefChecker#check_return_type)"
check_free_var_shared() {
  local fixture actual expected
  "$1" "$REPO_NATIVE/bench/fixtures/abstract_free_var_impl_shared.iyi" --expr > "$WORK/free-var-shared.out" 2>&1
  actual=$(grep "iyi: panic:" "$WORK/free-var-shared.out" | head -1)
  case "$actual" in
    *"$FREE_VAR_SHARED"*) ;;
    *) echo "decisive: abstract_free_var_impl_shared: expected a refusal naming the shared stand-in, got '${actual:-no refusal}'"; return 1 ;;
  esac
  "$1" "$REPO_NATIVE/bench/fixtures/abstract_free_var_base_shared.iyi" --expr > "$WORK/free-var-shared.out" 2>&1
  if grep -q "iyi: panic:" "$WORK/free-var-shared.out"; then
    echo "decisive: abstract_free_var_base_shared, which hosted accepts, is refused: $(grep -m1 'iyi: panic:' "$WORK/free-var-shared.out")"
    return 1
  fi
  fixture=abstract_free_var_base_class_return
  expected=$("$WORK/dump_hosted$EXE" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" --expr 2>&1 | grep "^ERROR:" | head -1 | sed 's/^ERROR: //')
  [ -n "$expected" ] || { echo "INVALID: hosted accepts $fixture"; return 2; }
  "$1" "$REPO_NATIVE/bench/fixtures/$fixture.iyi" --expr > "$WORK/free-var-shared.out" 2>&1
  actual=$(grep "iyi: panic:" "$WORK/free-var-shared.out" | head -1 | sed 's/.*iyi: panic: //')
  if [ "$actual" != "$expected" ]; then
    echo "decisive: $fixture: expected '$expected', got '${actual:-no refusal}'"
    return 1
  fi
  return 0
}
check_free_var_shared_diverge() {
  if ! "$IYI" build -o "$WORK_NATIVE/mut-freevar$EXE" "$REPO_NATIVE/bench/selfhost_semantic_exercise.iyi" >/dev/null 2>&1; then
    echo "INVALID MUTANT: visitor driver did not build"
    return 0
  fi
  check_free_var_shared "$WORK/mut-freevar$EXE"
}
if check_free_var_shared "$WORK/exercise$EXE"; then
  echo "  abstract_free_var_impl_shared refused by name, abstract_free_var_base_shared accepted and abstract_free_var_base_class_return refused as hosted does"
else
  echo "  FAIL: a free variable stand-in whose name a class shares is not told from the class"
  status=1
fi
prove_mutation "an implementation's unmapped free variable may share the requirement's name" "$SEM_ABS" \
  "      if base_names.includes?(name) || written_type?(name, holder)" \
  "      if false" \
  -- check_free_var_shared_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a requirement's free variable a class of its name shares is refused whatever the return type writes" "$SEM_ABS" \
  "      if (written_type?(name, base) || written_type?(name, holder)) && (written_within?(base_method.return_type, name) || written_within?(method.return_type, name))" \
  "      if written_type?(name, base) || written_type?(name, holder)" \
  -- check_free_var_shared_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a type parameter is equal to a class of its name" "$REPO/src/compiler/semantic/top_level.iyi" \
  "    return false if self.is_a?(TypeParameterType) != other.is_a?(TypeParameterType)" \
  "    nil" \
  -- check_free_var_shared_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "default values are compared as text" "$SEM" \
  "      return 0 if value1.nil? || value1 != value2" \
  "      return 0 if value1.nil? || value1.to_s != value2.to_s" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "number literals are equal by text, not value" "$REPO/src/compiler/syntax/ast.iyi" \
  "    value_key == other.value_key" \
  "    @value == other.value" \
  -- check_abstract_def_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a question method on the implicit object is not made a call on the subject" "$REPO/src/compiler/semantic/literal_expander.iyi" \
  "    if cond.is_a?(Call) && cond.as(Call).obj.is_a?(ImplicitObj)" \
  "    if false && cond.is_a?(Call)" \
  -- check_case_in_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the inherited hook is not expanded" "$SEM" \
  "      inherited_nodes = run_inherited_hooks(inherited_from, node, type)" \
  "      inherited_nodes = [] of ASTNode" \
  -- check_inherited_hook_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "only a literal condition leaves a branch unwalked" "$SEM_MAIN" \
  "    truth = cleanup_truth(node.cond)" \
  "    truth = literal_truthiness(node.cond)" \
  -- check_case_in_dead_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "what follows a return or a NoReturn call is walked" "$SEM_MAIN" \
  "            cut_here = true" \
  "            @inert_depth = @inert_depth - 1" \
  -- check_case_in_dead_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an unless is walked with its branches swapped" "$SEM_MAIN" \
  "      tree = If.new(node.cond, node.else, node.then).at(node)" \
  "      tree = If.new(node.cond, node.then, node.else).at(node)" \
  -- check_case_in_dead_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "live code that reaches an instantiation does not reach what it reached" "$SEM_MAIN" \
  "      reached.each { |callee| make_live(callee) }" \
  "      nil" \
  -- check_case_in_transitive_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A macro called through a type's path (sem_err_private_path_macro, sem_err_unexported_path_macro) is refused when it is
# private: written `private`, or left unmarked in a module unit, which says so in the unit's own words (R-2), worded for
# a call written inside the unit.
prove_mutation "a private macro is called through its type's path" "$SEM" \
  "  return nil unless visibility == Visibility::Private || iyi_unexported?(unit, visibility)" \
  "  return nil unless iyi_unexported?(unit, visibility)" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module unit's unmarked macro is called through the unit's path" "$SEM" \
  "  return nil unless visibility == Visibility::Private || iyi_unexported?(unit, visibility)" \
  "  return nil unless visibility == Visibility::Private" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a module unit's unmarked macro is refused as a private one" "$SEM" \
  "  return \"private macro '#{call.name}' called for #{written.to_s}\" unless unit.iyi_unit" \
  "  return \"private macro '#{call.name}' called for #{written.to_s}\"" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a call inside the unit is refused in the words for one outside it" "$SEM" \
  "    return true if current.object_id == unit.object_id" \
  "    return false if current.object_id == unit.object_id" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the top-level pass expands a private path macro statement" "$SEM" \
  "            raise(message)" \
  "            nil" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the typing expands a private path macro in a def body" "$SEM_MAIN" \
  "          if message = private_path_macro_error?(macro_scope.as(ModuleType), found.as(Macro), node, obj.as(Path), @scope || @current_type)" \
  "          if message = (found.nil? ? \"\" : nil)" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The path's alias is read as its target in a def body (pathmacro_alias_in_def): without it `F.mac` names no macro.
prove_mutation "the typing does not read a macro path's alias as its target" "$SEM_MAIN" \
  "      macro_scope = @program.remove_alias(macro_scope) if macro_scope.is_a?(AliasType)" \
  "      macro_scope = nil if macro_scope.is_a?(AliasType)" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# An included module is among the ancestors a path macro is found in (sem_err_included_path_macro,
# pathmacro_included_in_def): looked up only through superclasses, `Host.mm` names no macro.
prove_mutation "a path macro is not looked up in included modules" "$SEM" \
  "        found = walked.lookup_path_macro_in_scope?(call, seen)" \
  "        found = walked.is_a?(ClassType) ? walked.lookup_path_macro_in_scope?(call, seen) : nil" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A call from a file that imports the unit is outside it (pathmacro_unit/main.iyi): hosted words it "Only what a module
# marks `pub` is reachable from outside it".
prove_mutation "a call outside the unit is refused in the words for one inside it" "$SEM" \
  "    return false if current.is_a?(SemanticProgram)" \
  "    return true if current.is_a?(SemanticProgram)" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A `Foo.mac` statement the top-level pass read before Foo or its macro was declared (sem_err_late_path_macro,
# sem_err_reopened_path_macro, sem_err_inherited_late_path_macro) is refused by the main pass: without the record the
# main pass expands the macro, and without the check it expands it though the record is there.
prove_mutation "the top-level pass does not record a path call it expands no macro for" "$SEM" \
  "    @program.late_macro_calls[node] = @current_type if node.obj.nil? || node.obj.is_a?(Path)" \
  "    @program.late_macro_calls[node] = @current_type if node.obj.nil?" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the typing expands a path macro defined after its top-level call" "$SEM_MAIN" \
  "          if @program.late_macro_calls.has_key?(node)" \
  "          if false" \
  -- check_path_macro_errors_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# Both written sizes of a StaticArray, a literal and a constant, meet in static_array_size; without its check a
# negative size is instantiated and the program writes outside its storage.
prove_mutation "a StaticArray of a negative size is accepted" "$REPO/src/compiler/types/lookup.iyi" \
  "    if size.value < 0 # static-array-negative-size" \
  "    if false # static-array-negative-size" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# Hosted reads the size with `n.value.to_i?`, an Int32: a size past it, or one that is no integer, is refused where the
# type is written (sem_err_static_array_big, _big_suffix, _fraction; the constant's, _big_const), even for an alias
# nothing uses. sem_expr_static_array_sizes holds the sizes it takes, up to the largest Int32.
prove_mutation "a StaticArray of a size past an Int32 is accepted" "$REPO/src/compiler/types/lookup.iyi" \
  "      return size_not_integer(size_node.as(NumberLiteral)) unless size_node.as(NumberLiteral).value.to_i?" \
  "      nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a StaticArray sized by a big constant is accepted" "$REPO/src/compiler/types/lookup.iyi" \
  "          return size_not_integer(value.as(NumberLiteral)) unless value.as(NumberLiteral).value.to_i?" \
  "          nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# Locals with a written type (hosted MetaVar#freeze_type): sem_err_local_* carry hosted's refusals,
# sem_expr_declared_locals what hosted types, sem_local_symbol_enum the symbol hosted check_automatic_cast turns into an enum local's member (accepted by the port).
prove_mutation "an assignment to a declared local is not held to its written type" "$SEM_MAIN" \
  "    unless merged.subtype_of?(frozen)" \
  "    unless true || merged.subtype_of?(frozen)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a number literal written to a declared local keeps its own type" "$SEM_MAIN" \
  "    cast = assign_autocast(value, val_type, frozen, assign)" \
  "    cast = val_type" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a number literal declared to a float type keeps its own type" "$SEM_MAIN" \
  "        autocast = autocast_number_literal(val, decl_type)" \
  "        autocast = nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a local declared over an existing one is accepted" "$SEM_MAIN" \
  "    if (target = node.var).is_a?(Var) && local_already_declared?(target.as(Var).name, node)" \
  "    if (target = node.var).is_a?(Var) && false" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a declaration a loop types again counts as a second one" "$SEM_MAIN" \
  "      return existing.node.object_id != node.object_id" \
  "      return true" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# visit(Var) refuses a declared local with no value on this path, and since 045d58371 its last line refuses every read
# no local holds with the same words: disabling only the first refusal is an equivalent mutant, so both go.
prove_mutation_all "a declared local read before any assignment is left untyped, not refused" "$SEM_MAIN" \
  "refuse(node, \"read before assignment to local variable '#{node.name}'\")" \
  "untyped(node, \"a variable no local holds\")" \
  -- check_err_text_diverge sem_err_local_unassigned.iyi || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a Nil a branch merge adds to a declared local is accepted" "$SEM_MAIN" \
  "      unless declared.type.nilable?" \
  "      unless true || declared.type.nilable?" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a yielded block writes a captured declared local unchecked" "$SEM_MAIN" \
  "        writer_storage = LocalStorage.new(old_var_unions, old_nil_candidates, old_nil_resets, old_var_declared)" \
  "        writer_storage = LocalStorage.new(old_var_unions, old_nil_candidates, old_nil_resets, Hash(String, DeclaredLocal).new)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a proc literal writes a captured declared local unchecked" "$SEM_MAIN" \
  "    inner.var_declared = proc_declared" \
  "    inner.var_declared = Hash(String, DeclaredLocal).new" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an uninitialized local takes any later value" "$SEM_MAIN" \
  "    declare_local(name, node, declared.as(Type), declared, var)" \
  "    nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a declaration's value of another type is refused without hosted's text" "$SEM_MAIN" \
  "        return refuse(node.var, \"type must be #{shown_name(decl_type)}, not #{shown_name(val_type)}\") if node.var.is_a?(Var)" \
  "        nil" \
  -- check_err_text_diverge sem_err_local_value.iyi || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a symbol declared to an enum local is the member, not a mismatch hosted never gives" "$SEM_MAIN" \
  "        elsif node.var.is_a?(Var) && (member = symbol_enum_member_path(val, decl_type))" \
  "        elsif false && node.var.is_a?(Var) && (member = symbol_enum_member_path(val, decl_type))" \
  -- check_symbol_enum_refused || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A local declared without a value is in no flow until written; a yielded block's first write must still reach its
# written type (sem_err_local_block_unassigned, sem_err_local_block_redeclared, sem_expr_declared_widened).
prove_mutation "a block's write to a local declared without a value is not held to its written type" "$SEM_MAIN" \
  "        old_var_declared.each_key { |name| writer_owners[name] = writer_storage unless writer_owners.has_key?(name) }" \
  "        nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an uninitialized local over a local declared without a value is accepted" "$SEM_MAIN" \
  "    stored = @program.no_return_type if stored.nil? && !existing.nil? && !revisit" \
  "    nil" \
  -- check_err_text_diverge sem_err_local_uninitialized_declared.iyi || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "an integer literal one past Int64's maximum fits an Int64 while it is checked" "$REPO/src/compiler/semantic/math_interpreter.iyi" \
  "    when NumberKind::I64  then 9223372036854775807_u128" \
  "    when NumberKind::I64  then 9223372036854775808_u128" \
  -- check_err_text_diverge sem_err_local_overflow.iyi || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# Reads a declaration with a value reaches have every value the scope writes to the local (hosted MetaVar binding;
# sem_expr_declared_widened).
prove_mutation "a declaration typed again starts its reads from its value's type" "$SEM_MAIN" \
  "            flow = merge_flow(before, stored)" \
  "            flow = stored" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "the statements after a declaration a later write widens are not typed again" "$SEM_MAIN" \
  "      settle_from = declared_settle_index(node)" \
  "      settle_from = -1" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a declaration a write met only while typing widens is accepted" "$SEM_MAIN" \
  "      if unforeseen = declared_widened(log_mark, unforeseen_to)" \
  "      if unforeseen = declared_widened(log_mark, 0)" \
  -- check_err_text_diverge sem_local_declared_macro_write.iyi "$DECLARED_MACRO_REFUSAL" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# Hosted types a statement once and reports what fails there; a later widening write does not undo the refusal
# (sem_err_local_declared_{return,first_visit}).
prove_mutation "a refusal in statements typed again after a widening declaration is dropped" "$SEM_MAIN" \
  "        settled_refusal = kept_to > pass.refusal_mark" \
  "        settled_refusal = false" \
  -- check_err_text_diverge sem_err_local_declared_return.iyi || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# Hosted checks a value written to a declared instance variable before binding it, and names the value's type alone
# (sem_err_local_declared_ivar).
prove_mutation "an instance variable's refusal names the declared type joined to the value's" "$SEM_MAIN" \
  "must be #{shown_name(ivar.type)}, not #{shown_name(val_type)}\")"$'\n'"          end"$'\n'"          check_initialize_assign(node, ivar_node.name, ivar, mod_type)"$'\n'"          set_type(ivar_node, ivar.type)"$'\n'"        else"$'\n'"          ivar = MetaTypeVar" \
  "must be #{ivar.type.full_name}, not (#{ivar.type.full_name} | #{val_type.full_name})\")"$'\n'"          end"$'\n'"          check_initialize_assign(node, ivar_node.name, ivar, mod_type)"$'\n'"          set_type(ivar_node, ivar.type)"$'\n'"        else"$'\n'"          ivar = MetaTypeVar" \
  -- check_err_text_diverge sem_err_local_declared_ivar.iyi || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# What hosted types after the widening write sees the wider type: a refusal the narrower pass met there is not
# hosted's (sem_expr_declared_later_write).
prove_mutation "a refusal met after the widening write in a pass thrown away is kept" "$SEM_MAIN" \
  "        kept_to = declared_widened_at(pass.log_mark, @declared_log.size, kept_to) if widened" \
  "        nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A pass thrown away takes back what it yielded, returned and wrote (sem_expr_declared_escape: Box(Int32 | String)
# only, as hosted widens them with the local).
prove_mutation "a pass thrown away leaves its writes in block parameters, storage and return values" "$SEM_MAIN" \
  "          undo_settle_writes(pass.undo_mark)" \
  "          nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a yield in a pass thrown away keeps its argument in the block's parameter" "$SEM_MAIN" \
  "          note_settle_type(b_arg) if @own_settle_depth > 0" \
  "          nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A yield in an instance typed with the local's earlier type is hosted's earlier instantiation: the block parameter
# keeps its type (sem_expr_declared_block_param: (Box(Int32 | String) | Box(Int32))).
prove_mutation "a pass thrown away takes back what a callee's yield gave a block parameter" "$SEM_MAIN" \
  "          note_settle_type(b_arg) if @own_settle_depth > 0" \
  "          note_settle_type(b_arg) if @settle_depth > 0" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a return in a pass thrown away keeps its value in the def's type" "$SEM_MAIN" \
  "      note_settle_list(rts)"$'\n'"      rts << value_t" \
  "      rts << value_t" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A pass thrown away keeps the instances it typed, and the next pass reuses one typed with a block whose flow still
# holds, a block that reads a local of its writer too (c1..c20): each level of sem_expr_declared_chain is typed once.
prove_mutation "a pass thrown away throws away every instance it typed with a block" "$SEM_MAIN" \
  "      keep_settle_redo(k, undo_mark) if !tainted && block && @settle_depth > 0" \
  "      entry.dirty = true if entry && block && @settle_depth > 0" \
  -- check_declared_chain_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A call whose block's flow no longer holds (d1..d20 write the widening local, e1..e20 and f1..f20 read it) types the
# callee's clone again in place: the calls in it keep their nodes and their keys, and their blocks' flows name the
# clone's storage, which it keeps; each takes the instance typed for its entry before, so each level is typed twice.
prove_mutation "a call whose instance does not hold types a fresh clone" "$SEM_MAIN" \
  "        if latest.block_flow && @speculation.block_records.has_key?(latest.definition)" \
  "        if false" \
  -- check_declared_chain_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a call takes only the instance its key was typed for last" "$SEM_MAIN" \
  "            held = held_variant(k, latest)" \
  "            held = nil" \
  -- check_declared_chain_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a clone typed again in place starts from new storage" "$SEM_MAIN" \
  "    reused_unions = (block && @speculation.block_records.has_key?(target_def)) ? @def_var_unions[target_def]? : nil" \
  "    reused_unions = nil" \
  -- check_declared_chain_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A settled pass that took an instance typed for an earlier entry, after its clone was typed for another, is typed
# again with fresh clones (sem_expr_declared_variant: `h`'s yield and the block's `r` are (Int32 | String | Nil)).
prove_mutation "a settled pass keeps an instance whose clone holds another typing's types" "$SEM_MAIN" \
  "        retype_stale = !widened && !closured_widened && !@speculation.fresh && @speculation.stale_hits > pass.stale_mark" \
  "        retype_stale = false" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The block given to `run` in b1..b20 writes the widening local, so the next pass types `run`'s clone again and the
# block in it, with its own new storage; the call in the block, whose block names no local, still takes its instance.
prove_mutation "a block typed again in a pass misses the instances its calls typed with a block naming no local" "$SEM_MAIN" \
  "    return false unless flow.storage.object_id == @var_unions.object_id || (@settle_depth > 0 && flow.names.empty?)" \
  "    return false unless flow.storage.object_id == @var_unions.object_id" \
  -- check_declared_chain_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A forwarding block (`fa1 { yield }` in `fa0`'s clone) names no local, but its yields run the block the clone was
# given, whose flow widens: when the clone is typed again in place, the instance holds only for the entry of that block
# (sem_expr_declared_forward: every level's call and yield are (Int32 | String), as hosted's).
prove_mutation "a forwarding block's instance holds whatever the block its yields run reads" "$SEM_MAIN" \
  "    BlockFlow.new(storage, walk.names, entry, delta, walk.yields ? yield_entry(outer_block, outer_context) : nil, scan.types, reads)" \
  "    BlockFlow.new(storage, walk.names, entry, delta, nil, scan.types, reads)" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# b1..b20 forward with `{ yield }` up to the block `b1 { 2 }`, which names no local: the entry their yields run holds
# in every pass, so each level takes its instance, and is typed once.
prove_mutation "a forwarding block's instance never holds in a pass typed again" "$SEM_MAIN" \
  "      return false unless now.size == recorded.size" \
  "      return false" \
  -- check_declared_chain_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# The instance a pass thrown away typed with a block is reused with the writes its typing made, a return from the
# block among them (`early` in sem_expr_declared_escape: (Int32 | String)).
prove_mutation "a reused instance does not make again the writes a pass thrown away took back" "$SEM_MAIN" \
  "          redo_settle_writes(writes)" \
  "          nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A proc literal reading a declared local before the widening write is typed again with the wider type
# (sem_expr_declared_proc: Proc((Int32 | String)), as hosted binds the captured read to the MetaVar).
prove_mutation "a proc literal typed in a pass thrown away keeps its narrower type" "$SEM_MAIN" \
  "      note_settle_type(node)"$'\n'"      set_type(node, TypeQueries.proc_of" \
  "      set_type(node, TypeQueries.proc_of" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# A literal in a literal is typed by the outer one's visitor, which journals into the same list (`nested` in
# sem_expr_declared_proc: Proc(Proc((Bool | Int32)))).
prove_mutation "a proc literal's body keeps its own journal" "$SEM_MAIN" \
  "    inner.settle_undo = @settle_undo" \
  "    inner.settle_undo = [] of SettleUndo" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# An instance typed without a block in a pass thrown away is kept, so its own writes stay (`in_def` in
# sem_expr_declared_proc).
prove_mutation "a pass thrown away takes back the writes of an instance it keeps" "$SEM_MAIN" \
  "    @settle_undo.truncate(0, undo_mark) if block.nil? && @settle_undo.size > undo_mark" \
  "    nil" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

# sem_expr_declared_unsettled: 35 declared locals each widened by the next one's write, a pass per link of the chain;
# the passes a list may settle in grow with the locals it declares (the typed trees equal hosted's, section 3).
prove_mutation "a list settles in 32 passes whatever the locals it declares" "$SEM_MAIN" \
  "    @declared_settle_limit[node] = SETTLE_PASSES + scan.declared.size" \
  "    @declared_settle_limit[node] = SETTLE_PASSES" \
  -- check_expr_outputs_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
echo "  $MUTATIONS_RUN mutation proofs run"

echo
if [ "$status" -eq 0 ]; then
  echo "== ALL SELFHOST SEMANTIC CHECKS PASSED"
else
  echo "== SELFHOST SEMANTIC CHECKS FAILED"
fi
exit $status

#!/usr/bin/env bash
# Burn-down gate for declaration parity between the iyi semantic port and the
# hosted front end's top-level pass (specification S1b).
#
# Fixtures are analysed bare. Corpus files are analysed bare, as their floors
# were measured, and a file the bare analysis refuses (one that imports the
# prelude's names) is analysed the way a build loads it, the prelude first.
# The hosted pass (bench/selfhost_semantic_declarations_oracle.cr) and the iyi port
# (bench/selfhost_semantic_declarations_exercise.iyi) both search IYI_PATH, set
# below to this checkout's src/. Both print one text dump of the declarations the
# file itself makes: defs, types, nested types, their visibility, superclasses,
# type variables, enum members, aliases and constants. A declaration belongs to
# the file when its location is the file, so an imported file's declarations are
# not repeated. The dump is split into records, one per declaration header
# (a "Type:" or "Def:" line) with its own property lines. A record agrees when
# both sides print it identically. The gate counts agreeing records per file.
#
#   bash bench/selfhost_semantic_declarations_exercise.sh
#
# Verifies:
#   1. The oracle and the port's driver build.
#   2. Every bench/fixtures/semdecl_*.iyi is dumped byte-identical by both sides.
#   2g. bench/fixtures/deep_class_chain.iyi, a class chain 32 deep, is dumped
#        identically by both sides, and by the port within a time bound: a
#        variable walk that asks a superclass twice doubles at every level.
#        The declaration pass makes one of the four walks, so the driver's
#        --variable-walks makes all four on the deepest class, under the bound.
#   3-5. Corpora burn-down: the port's own source (src/compiler), the prelude
#        (src/iyi), std (src/std) and the samples (samples/iyi). Each file's
#        agreeing-record count is checked against the committed floor
#        (bench/selfhost_semantic_declarations.floor), which may only rise. A
#        file the oracle cannot analyse fails the gate with its reason.
#        A file the port rejects counts zero and is reported PORT.
#        One case is not a fall: a file that itself lost declarations, so that
#        the oracle reports fewer than the floor and the port agrees with every
#        one. That is FILE SHRANK, and the raise command writes the row down to
#        the file's own count with a note (section 4b proves both sides).
#   6. Guarded mutation proofs on the fixtures (bench/lib/mutation.sh).
#
# Environment:
#   SEMDECL_RAISE=1         write the floor up to the measured counts (a row falls only for FILE SHRANK)
#   SEMDECL_FILES=<f>       measure only the repo-relative paths listed in <f>
#   SEMDECL_FLOOR=<f>       read and write this floor file instead of the default
#
# Exit status 0 when every check passes, 1 otherwise.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo "Python is required for the floor and mutation helpers" >&2; exit 1; fi
REPO_NATIVE="$(native_path "$REPO")"
cd "$REPO" || exit 1
export PWD="$REPO"
IYI="$REPO/bin/iyi"
HOSTED_COMPILER="$REPO/bin/crystal"
FLOOR_FILE="${SEMDECL_FLOOR:-$REPO/bench/selfhost_semantic_declarations.floor}"
RAISE="${SEMDECL_RAISE:-0}"
FILES_LIST="${SEMDECL_FILES:-}"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")"
LC_ALL=C
export LC_ALL
export IYI_CACHE_DIR="$WORK_NATIVE/cache"


export IYI_PATH="$REPO_NATIVE/src"
trap 'rm -rf "$WORK"' EXIT INT TERM

ORACLE="$WORK/oracle$EXE"
PORT="$WORK/port$EXE"
RESULTS="$WORK/results.tsv"
VERDICTS="$WORK/verdicts.tsv"
status=0
: > "$RESULTS"

. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/bounded_run.sh"
# The gate's own environment decides what the driver and the oracle see: a define set by the caller would make
# every fixture run below carry it, and a proof that depends on its absence would pass or fail by accident.
unset IYI_DECLARATION_FLAGS IYI_DECLARATION_MODE
llvm_bridge_text=$(llvm_bridge_build_args) || { echo "FAILED to discover LLVM bridge build arguments"; exit 1; }
IYI_DECLARATION_FLAGS=$(printf '%s\n' "$llvm_bridge_text" | awk '/^-D/ { sub(/^-D/, ""); printf "%s ", $0 }')

# Splits a dump into records, one per "Type:", "Def:", "Ivar:" or "IvarOrder:" header line,
# each with its own property lines, joined onto one line with the record separator \036.
records() {
  awk '
    function flush() { if (cur != "") print cur }
    /^ *(Type|Def|Ivar|IvarOrder): / { flush(); cur = $0; next }
    { if (cur != "") cur = cur "\036" $0 }
    END { flush() }
  ' "$1"
}

# Number of records of FILE that also occur in REFERENCE, counted with multiplicity.
agreeing() {
  records "$1" | sort > "$WORK/agree_a"
  records "$2" | sort > "$WORK/agree_b"
  comm -12 "$WORK/agree_a" "$WORK/agree_b" | wc -l | tr -d ' '
}

echo "== 1. Building the hosted declaration oracle and the port's declaration driver"
LLVM_CONFIG="${LLVM_CONFIG:-$(command -v llvm-config || true)}" CRYSTAL_PATH="$REPO_NATIVE/src" "$HOSTED_COMPILER" build -Di_know_what_im_doing \
  -o "$WORK_NATIVE/oracle$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_oracle.cr" > "$WORK/oracle_build.log" 2>&1 \
  || { cat "$WORK/oracle_build.log"; echo "FAILED to build the oracle"; exit 1; }
"$IYI" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/port_build.log" 2>&1 \
  || { cat "$WORK/port_build.log"; echo "FAILED to build the port's declaration driver"; exit 1; }
echo "  built: oracle, port driver"

echo "== 1b. The absolute-path rule: a drive path is read as given, never prefixed with the working directory"
ABS_EXPECT="$WORK/absolute_path.expect"
printf '%s\n' "/x => true" "bench/x => false" "D:/a/b => true" 'D:\a => true' "d:/a => true" "D:x => false" "C: => false" " => false" "9:/a => false" "/ => true" > "$ABS_EXPECT"
MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$WORK/port$EXE" --absolute-path "/x" "bench/x" "D:/a/b" 'D:\a' "d:/a" "D:x" "C:" "" "9:/a" "/" > "$WORK/absolute_path.out" 2>&1
if cmp -s "$ABS_EXPECT" "$WORK/absolute_path.out"; then
  echo "  absolute path rule: 10 of 10 cases"
else
  echo "  absolute path rule: DIVERGED from the expected answers"
  diff -u "$ABS_EXPECT" "$WORK/absolute_path.out"
  status=1
fi

echo "== 1c. IYI_PATH preserves drive letters and splits host path lists"
if [ "$HOST_OS" = windows ]; then
  path_list='C:/first;D:/second'
  printf '%s\n' 'C:/first' 'D:/second' > "$WORK/search_path.expect"
else
  path_list='/first:/second'
  printf '%s\n' '/first' '/second' > "$WORK/search_path.expect"
fi
IYI_PATH="$path_list" "$PORT" --search-path > "$WORK/search_path.out" 2>&1
if cmp -s "$WORK/search_path.expect" "$WORK/search_path.out"; then
  echo "  search path: both entries preserved"
else
  echo "  search path: DIVERGED from the expected entries"
  diff -u "$WORK/search_path.expect" "$WORK/search_path.out"
  status=1
fi

echo
echo "== 2. Fixtures: every declaration dumped identically by both sides"
fixture_count=0
fixture_bad=0
total_matched=0
for fixture in "$REPO"/bench/fixtures/semdecl_*.iyi "$REPO"/bench/fixtures/semdecl_*/*.iyi "$REPO"/bench/fixtures/semdecl_*/*/*.iyi; do
  rel="${fixture#$REPO/}"
  fixture_count=$((fixture_count + 1))
  # The typed fixtures (semdecl_ivar_typed_*) are declared with the type system installed: the
  # generic arguments and virtual types of explicit instance variables need it. The oracle and the
  # port both print the instance variables of generic instances with --typed, on these fixtures only.
  oracle_mode=""
  port_mode=""
  case "$(basename "$fixture")" in
    semdecl_ivar_typed_*) oracle_mode="--typed"; port_mode="--typed" ;;
  esac
  if ! "$ORACLE" $oracle_mode "$REPO_NATIVE/$rel" > "$WORK/fx_o.txt" 2> "$WORK/fx_oe.txt"; then
    echo "  $rel: ORACLE REJECTS: $(head -n 1 "$WORK/fx_oe.txt")"
    fixture_bad=$((fixture_bad + 1)); status=1; continue
  fi
  if ! "$PORT" $port_mode "$REPO_NATIVE/$rel" > "$WORK/fx_p.txt" 2> "$WORK/fx_pe.txt"; then
    echo "  $rel: PORT REJECTS: $(head -n 1 "$WORK/fx_pe.txt")"
    fixture_bad=$((fixture_bad + 1)); status=1; continue
  fi
  if cmp -s "$WORK/fx_o.txt" "$WORK/fx_p.txt"; then
    n=$(agreeing "$WORK/fx_o.txt" "$WORK/fx_p.txt")
    total_matched=$((total_matched + n))
    echo "  $rel: identical ($n declarations)"
  else
    echo "  $rel: DECLARATIONS DIFFER"
    diff "$WORK/fx_o.txt" "$WORK/fx_p.txt" | head -n 20
    fixture_bad=$((fixture_bad + 1)); status=1
  fi
done
echo "  Parity summary: $((fixture_count - fixture_bad))/$fixture_count fixtures identical ($total_matched declarations compared)"

echo "== 2g. A class chain 32 deep is declared identically by both sides, by the port within a bound"
# A variable walk that asks a superclass and then asks it again through `parents` doubles at
# every level of the chain, so the port's run is bounded. The file is not a semdecl_* fixture:
# no other run of the port in this gate is left waiting on a copy that walks twice.
DEEP_CHAIN_SECONDS=20
DEEP_CHAIN="$REPO_NATIVE/bench/fixtures/deep_class_chain.iyi"
deep_chain_ok=0
if ! "$ORACLE" "$DEEP_CHAIN" > "$WORK/deep_o.txt" 2> "$WORK/deep_oe.txt"; then
  echo "  ORACLE REJECTS the deep chain: $(head -n 1 "$WORK/deep_oe.txt")"
elif ! bounded_run "$DEEP_CHAIN_SECONDS" "$PORT" "$WORK/deep_p" "$DEEP_CHAIN"; then
  if [ -e "$WORK/deep_p.timeout" ]; then
    echo "  the port did not declare the deep chain within $DEEP_CHAIN_SECONDS seconds"
  else
    echo "  the port's run on the deep chain could not be observed"
  fi
elif [ "$(cat "$WORK/deep_p.status")" != 0 ]; then
  echo "  PORT REJECTS the deep chain: $(head -n 1 "$WORK/deep_p.err")"
elif ! cmp -s "$WORK/deep_o.txt" "$WORK/deep_p.out"; then
  echo "  the deep chain's DECLARATIONS DIFFER"
  diff "$WORK/deep_o.txt" "$WORK/deep_p.out" | head -n 20
else
  echo "  identical ($(agreeing "$WORK/deep_o.txt" "$WORK/deep_p.out") declarations), within the $DEEP_CHAIN_SECONDS second bound"
  deep_chain_ok=1
fi
[ "$deep_chain_ok" -eq 1 ] || status=1

# The declaration pass reaches lookup_instance_var? only. all_instance_vars, all_class_vars and
# lookup_class_var? are asked of the deepest class directly, with a name no class declares for
# the two lookups: a walk that asks twice costs 2^32 in each.
deep_walks_ok=0
DEEP_WALKS_WANT="$(printf 'instance variables 33\nclass variables 1\nundeclared instance variable nil\nundeclared class variable nil\n')"
if ! bounded_run "$DEEP_CHAIN_SECONDS" "$PORT" "$WORK/deep_w" --variable-walks "$DEEP_CHAIN"; then
  if [ -e "$WORK/deep_w.timeout" ]; then
    echo "  the variable walks of the deepest class did not end within $DEEP_CHAIN_SECONDS seconds"
  else
    echo "  the port's variable walks on the deep chain could not be observed"
  fi
elif [ "$(cat "$WORK/deep_w.status")" != 0 ] || [ "$(cat "$WORK/deep_w.out")" != "$DEEP_WALKS_WANT" ]; then
  echo "  the variable walks of the deepest class DIFFER"
  cat "$WORK/deep_w.out" "$WORK/deep_w.err"
else
  echo "  the four variable walks of DeepChain32: 33 instance variables, 1 class variable, no undeclared name found, within the $DEEP_CHAIN_SECONDS second bound"
  deep_walks_ok=1
fi
[ "$deep_walks_ok" -eq 1 ] || status=1

echo "== Entry class-variable types are still checked in the declaration phase"
missing_cvar="$REPO_NATIVE/bench/fixtures/cvar_import/missing_entry.iyi"
oracle_rc=0
port_rc=0
"$ORACLE" "$missing_cvar" > "$WORK/cvar_missing_o" 2> "$WORK/cvar_missing_oe" || oracle_rc=$?
"$PORT" "$missing_cvar" > "$WORK/cvar_missing_p" 2> "$WORK/cvar_missing_pe" || port_rc=$?
if [ "$oracle_rc" -ne 2 ] || [ "$port_rc" -eq 0 ] ||
   ! grep -q '^ERROR: undefined constant MissingClassVarType' "$WORK/cvar_missing_oe" ||
   ! grep -q 'undefined constant MissingClassVarType' "$WORK/cvar_missing_pe"; then
  echo "  entry class variable: oracle and port did not both reject the missing type"
  status=1
else
  echo "  entry class variable: both reject the missing type"
fi

echo "== 2b. Lib fun records once the type system is installed: generic argument types resolved"
echo "  (a port-side pin: the oracle has no dump of lib fun types, so the expected lines are the types the fixture declares, written by hand)"
lib_types_expected="$REPO/bench/selfhost_semantic_declarations_lib_types.expected"
if ! "$PORT" --lib-types "$REPO_NATIVE/bench/fixtures/semdecl_lib_types.iyi" > "$WORK/lt_p.txt" 2> "$WORK/lt_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/lt_pe.txt")"; status=1
else
  awk '/^lib LibTypes\./' "$WORK/lt_p.txt" > "$WORK/lt_pin.txt"
  if cmp -s "$WORK/lt_pin.txt" "$lib_types_expected"; then
    echo "  semdecl_lib_types.iyi: $(awk 'END{print NR}' "$WORK/lt_pin.txt") lib funs pinned"
  else
    echo "  semdecl_lib_types.iyi: PIN DIFFERS"
    diff "$lib_types_expected" "$WORK/lt_pin.txt" | head -n 20
    status=1
  fi
fi
echo "== Virtual subtype and metaclass compatibility"
if ! "$ORACLE" --virtual-subtype "$REPO_NATIVE/bench/fixtures/semdecl_virtual_subtype.iyi" > "$WORK/virtual_oracle" 2>&1 ||
   ! "$PORT" --virtual-subtype "$REPO_NATIVE/bench/fixtures/semdecl_virtual_subtype.iyi" > "$WORK/virtual_port" 2>&1 ||
   ! cmp -s "$WORK/virtual_oracle" "$WORK/virtual_port"; then
  echo "  virtual subtype DIFFERS"; diff "$WORK/virtual_oracle" "$WORK/virtual_port"; status=1
fi
echo "== Definition owner and cloned owner"
if ! "$ORACLE" --def-owner "$REPO_NATIVE/bench/fixtures/semdecl_def_owner.iyi" > "$WORK/owner_oracle" 2>&1 ||
   ! "$PORT" --def-owner "$REPO_NATIVE/bench/fixtures/semdecl_def_owner.iyi" > "$WORK/owner_port" 2>&1 ||
   ! cmp -s "$WORK/owner_oracle" "$WORK/owner_port"; then
  echo "  definition owner DIFFERS"; diff "$WORK/owner_oracle" "$WORK/owner_port"; status=1
fi
echo "== Enum primitive definitions and result types"
if ! "$ORACLE" --enum-primitives "$REPO_NATIVE/bench/fixtures/semdecl_enum_primitives.iyi" > "$WORK/enum_primitive_oracle" 2>&1 ||
   ! "$PORT" --enum-primitives "$REPO_NATIVE/bench/fixtures/semdecl_enum_primitives.iyi" > "$WORK/enum_primitive_port" 2>&1 ||
   ! cmp -s "$WORK/enum_primitive_oracle" "$WORK/enum_primitive_port"; then
  echo "  enum primitives DIFFER"; diff "$WORK/enum_primitive_oracle" "$WORK/enum_primitive_port"; status=1
fi
echo "== Nested pointer lib signatures"
if ! "$ORACLE" --lib-starstar "$REPO_NATIVE/bench/fixtures/semdecl_lib_starstar.iyi" > "$WORK/lib_starstar_oracle" 2>&1 ||
   ! "$PORT" --lib-types "$REPO_NATIVE/bench/fixtures/semdecl_lib_starstar.iyi" > "$WORK/lib_starstar_all" 2>&1; then
  echo "  nested pointer signatures could not be read"; status=1
else
  awk '/^lib LibBytes\./' "$WORK/lib_starstar_all" > "$WORK/lib_starstar_port"
  if ! cmp -s "$WORK/lib_starstar_oracle" "$WORK/lib_starstar_port"; then
    echo "  nested pointer signatures DIFFER"; diff "$WORK/lib_starstar_oracle" "$WORK/lib_starstar_port"; status=1
  fi
fi
echo "== Enum annotations"
if ! "$ORACLE" --enum-annotations "$REPO_NATIVE/bench/fixtures/semdecl_enum_annotations.iyi" > "$WORK/enum_annotations_oracle" 2>&1 ||
   ! "$PORT" --enum-annotations "$REPO_NATIVE/bench/fixtures/semdecl_enum_annotations.iyi" > "$WORK/enum_annotations_port" 2>&1 ||
   ! cmp -s "$WORK/enum_annotations_oracle" "$WORK/enum_annotations_port"; then
  echo "  enum annotations DIFFER"; diff "$WORK/enum_annotations_oracle" "$WORK/enum_annotations_port"; status=1
fi
echo "== Class variable generic types after type system installation"
if ! "$PORT" --classvar-generic "$REPO_NATIVE/bench/fixtures/semdecl_classvar_generic.iyi" > "$WORK/classvar_result" 2>&1; then
  cat "$WORK/classvar_result"; status=1
fi
echo "== Enum member semantic type: E::B has type E"
enum_type_expected="$WORK/enum_type_expected"
printf '%s\n' 'E::B E' > "$enum_type_expected"
if ! "$PORT" --enum-member-type "$REPO_NATIVE/bench/fixtures/semdecl_enum_member_type.iyi" > "$WORK/enum_type_actual" 2>&1 ||
   ! cmp -s "$WORK/enum_type_actual" "$enum_type_expected"; then
  echo "  enum member type DIFFERS"; status=1
fi
printf 'first binary\nsecond binary\nthird binary\n' > "$WORK/primitive_expected"
if ! "$PORT" --primitive-annotations "$REPO_NATIVE/bench/fixtures/semdecl_primitive_annotations.iyi" > "$WORK/primitive_actual" 2>&1 ||
   ! cmp -s "$WORK/primitive_actual" "$WORK/primitive_expected"; then
  echo "  primitive annotations DIFFER"; status=1
fi


echo "== 2b'. Constant facts once the program is declared: constants in declaration order, the predefined constants, a class variable's owner"
echo "  (a port-side pin: the oracle has no dump of these, so the expected lines are written by hand)"
const_facts_expected="$REPO/bench/selfhost_semantic_declarations_const_facts.expected"
if ! "$PORT" --const-facts "$REPO_NATIVE/bench/fixtures/semdecl_const_facts.iyi" > "$WORK/cf_full.txt" 2> "$WORK/cf_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/cf_pe.txt")"; status=1
else
  awk '/^(const (A|B|C) |predef |cvar )/' "$WORK/cf_full.txt" > "$WORK/cf_pin.txt"
  if cmp -s "$WORK/cf_pin.txt" "$const_facts_expected"; then
    echo "  semdecl_const_facts.iyi: $(awk 'END{print NR}' "$WORK/cf_pin.txt") facts pinned"
  else
    echo "  semdecl_const_facts.iyi: PIN DIFFERS"
    diff "$const_facts_expected" "$WORK/cf_pin.txt" | head -n 20
    status=1
  fi
fi
echo "== 2b''. Link annotations once the program is declared: a lib's @[Link] records, in declaration order, positional and named"
echo "  (a port-side pin: the expected lines are written by hand; the oracle's own dump of the same fixture must agree with them)"
link_annotations_expected="$REPO/bench/selfhost_semantic_declarations_link_annotations.expected"
link_oracle_ok=0
if ! "$PORT" --link-annotations "$REPO_NATIVE/bench/fixtures/semdecl_link_annotations.iyi" > "$WORK/la_p.txt" 2> "$WORK/la_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/la_pe.txt")"; status=1
else
  awk '/^link /' "$WORK/la_p.txt" > "$WORK/la_pin.txt"
  if ! "$ORACLE" --link-annotations "$REPO_NATIVE/bench/fixtures/semdecl_link_annotations.iyi" > "$WORK/la_o.txt" 2> "$WORK/la_oe.txt"; then
    echo "  ORACLE REJECTS: $(head -n 1 "$WORK/la_oe.txt")"; status=1
  elif ! cmp -s "$WORK/la_o.txt" "$link_annotations_expected"; then
    echo "  semdecl_link_annotations.iyi: ORACLE DIFFERS FROM THE PIN"
    diff "$link_annotations_expected" "$WORK/la_o.txt" | head -n 20
    status=1
  elif cmp -s "$WORK/la_pin.txt" "$link_annotations_expected"; then
    link_oracle_ok=1
    echo "  semdecl_link_annotations.iyi: $(awk 'END{print NR}' "$WORK/la_pin.txt") link records pinned, and the oracle agrees"
  else
    echo "  semdecl_link_annotations.iyi: PIN DIFFERS"
    diff "$link_annotations_expected" "$WORK/la_pin.txt" | head -n 20
    status=1
  fi
fi
echo "== 2d. Total mode with the type system installed: an unresolved superclass is carried past; the class takes the default superclass"
total_typed_expected="$REPO/bench/selfhost_semantic_declarations_total_typed.expected"
if ! "$PORT" --total-typed "$REPO_NATIVE/bench/fixtures/total_unresolved_superclass.iyi" > "$WORK/tt_p.txt" 2> "$WORK/tt_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/tt_pe.txt")"; status=1
elif cmp -s "$WORK/tt_p.txt" "$total_typed_expected"; then
  echo "  total_unresolved_superclass.iyi: pinned (carried refusal, default superclass)"
else
  echo "  total_unresolved_superclass.iyi: PIN DIFFERS"
  diff "$total_typed_expected" "$WORK/tt_p.txt" | head -n 20
  status=1
fi
echo "== 2e. A constant read in a metaclass scope is the class's own: HELD read in def self.acquire"
scope_expected="$REPO/bench/selfhost_semantic_declarations_scope_lookup.expected"
if ! "$PORT" --scope-lookup "$REPO_NATIVE/bench/fixtures/semdecl_metaclass_scope.iyi" Lock HELD > "$WORK/sl_p.txt" 2> "$WORK/sl_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/sl_pe.txt")"; status=1
elif cmp -s "$WORK/sl_p.txt" "$scope_expected"; then
  echo "  semdecl_metaclass_scope.iyi: Lock::HELD found from the metaclass"
else
  echo "  semdecl_metaclass_scope.iyi: PIN DIFFERS"
  diff "$scope_expected" "$WORK/sl_p.txt" | head -n 20
  status=1
fi
echo "== 2f. Post-declaration re-resolution: explicit instance variables re-resolved when type system installs after declarations"
if ! "$ORACLE" --typed "$REPO_NATIVE/bench/fixtures/semdecl_ivar_typed_generic.iyi" > "$WORK/rr_o.txt" 2> "$WORK/rr_oe.txt"; then
  echo "  ORACLE REJECTS: $(head -n 1 "$WORK/rr_oe.txt")"; status=1
elif ! "$PORT" --typed-reresolve "$REPO_NATIVE/bench/fixtures/semdecl_ivar_typed_generic.iyi" > "$WORK/rr_p.txt" 2> "$WORK/rr_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/rr_pe.txt")"; status=1
elif cmp -s "$WORK/rr_o.txt" "$WORK/rr_p.txt"; then
  echo "  semdecl_ivar_typed_generic.iyi: re-resolution identical to oracle"
else
  echo "  semdecl_ivar_typed_generic.iyi: RE-RESOLUTION DIFFERS"
  diff "$WORK/rr_o.txt" "$WORK/rr_p.txt" | head -n 20
  status=1
fi

echo "== 2c. Prelude parent chains: Nil, Object, Reference, Value, Int32, String and a user class, identical to the oracle"
if ! "$ORACLE" --chain "$REPO_NATIVE/bench/fixtures/semdecl_prelude_chain.iyi" > "$WORK/chain_o.txt" 2> "$WORK/chain_oe.txt"; then
  echo "  ORACLE REJECTS: $(head -n 1 "$WORK/chain_oe.txt")"; status=1
elif ! "$PORT" --chain "$REPO_NATIVE/bench/fixtures/semdecl_prelude_chain.iyi" > "$WORK/chain_p.txt" 2> "$WORK/chain_pe.txt"; then
  echo "  PORT REJECTS: $(head -n 1 "$WORK/chain_pe.txt")"; status=1
elif cmp -s "$WORK/chain_o.txt" "$WORK/chain_p.txt"; then
  echo "  parent chains identical ($(awk 'END{print NR}' "$WORK/chain_o.txt") lines)"
else
  echo "  parent chains DIFFER"; status=1
fi
echo
echo
echo "== 2b. Built-in types: the program's initial types dumped identically (a burn-down row)"
if ! "$ORACLE" --initial > "$WORK/init_o.txt" 2> "$WORK/init_oe.txt"; then
  b_nodes=0; b_matched=0; b_note="ORACLE: $(head -n 1 "$WORK/init_oe.txt")"
elif ! "$PORT" --initial > "$WORK/init_p.txt" 2> "$WORK/init_pe.txt"; then
  b_nodes=$(records "$WORK/init_o.txt" | wc -l | tr -d ' '); b_matched=0
  b_note="PORT: $(head -n 1 "$WORK/init_pe.txt")"
else
  b_nodes=$(records "$WORK/init_o.txt" | wc -l | tr -d ' ')
  b_matched=$(agreeing "$WORK/init_o.txt" "$WORK/init_p.txt")
  b_note="-"
fi
echo "  built-in types: $b_matched of $b_nodes agree"
printf 'builtins\t<initial>\t%s\t%s\t%s\n' "$b_nodes" "$b_matched" "$b_note" >> "$RESULTS"


measure() {
  corpus="$1"
  rel="$2"
  abs="$REPO_NATIVE/$2"
  mode=bare
  note="-"
  if ! IYI_DECLARATION_MODE=bare IYI_DECLARATION_FLAGS="$IYI_DECLARATION_FLAGS" "$ORACLE" "$abs" > "$WORK/o.txt" 2> "$WORK/o.err"; then
    # Bare refuses a file that uses the prelude's names: it is analysed with the prelude loaded first.
    note="entry: bare refused it: $(head -n 1 "$WORK/o.err" | tr '\t' ' ')"
    mode=entry
  elif grep -q '^import ' "$REPO/$2" &&
    ! IYI_DECLARATION_MODE=bare IYI_DECLARATION_FLAGS="$IYI_DECLARATION_FLAGS" "$PORT" "$abs" > "$WORK/p.txt" 2> "$WORK/p.err"; then
    # Bare, the oracle reads no imported file and the port reads them all: one of them uses the prelude's names.
    note="entry: an import needs the prelude: $(head -n 1 "$WORK/p.err" | tr '\t' ' ')"
    mode=entry
  fi
  if IYI_DECLARATION_MODE="$mode" IYI_DECLARATION_FLAGS="$IYI_DECLARATION_FLAGS" "$ORACLE" "$abs" > "$WORK/o.txt" 2> "$WORK/o.err"; then
    nodes=$(records "$WORK/o.txt" | wc -l | tr -d ' ')
    if IYI_DECLARATION_MODE="$mode" IYI_DECLARATION_FLAGS="$IYI_DECLARATION_FLAGS" "$PORT" "$abs" > "$WORK/p.txt" 2> "$WORK/p.err"; then
      matched=$(agreeing "$WORK/o.txt" "$WORK/p.txt")
    else
      matched=0
      note="PORT: $(head -n 1 "$WORK/p.err" | tr '\t' ' ')"
    fi
  else
    nodes=0
    matched=0
    note="ORACLE: $(head -n 1 "$WORK/o.err" | tr '\t' ' ')"
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$corpus" "$rel" "$nodes" "$matched" "$note" >> "$RESULTS"
}

echo
if [ -n "$FILES_LIST" ]; then
  echo "== 3. Measuring the files listed in $FILES_LIST"
  while IFS= read -r rel; do
    case "$rel" in
      ""|"#"*) continue ;;
    esac
    measure subset "$rel"
  done < "$FILES_LIST"
else
  echo "== 3. Measuring the port's source, the prelude, std and the samples"
  find "$REPO/src/compiler" -name '*.iyi' | sort | while IFS= read -r f; do measure compiler "${f#$REPO/}"; done
  for f in "$REPO"/src/iyi/*.iyi; do measure prelude "${f#$REPO/}"; done
  for f in "$REPO"/src/std/*.iyi; do measure std "${f#$REPO/}"; done
  for f in "$REPO"/samples/iyi/*.iyi; do measure samples "${f#$REPO/}"; done
fi
echo "  $(wc -l < "$RESULTS" | tr -d ' ') files measured"

echo "== 3b. Whole program: every compiler and prelude file, with the prelude and its import closure loaded (total mode)"
WHOLE="$WORK/whole.tsv"
CARRIED="$WORK/carried.tsv"
: > "$WHOLE"
: > "$CARRIED"
for f in $(find "$REPO/src/compiler" -name '*.iyi' | sort) "$REPO"/src/iyi/*.iyi; do
  rel="${f#$REPO/}"
  if "$PORT" --total "$(native_path "$f")" > "$WORK/w_o.txt" 2> "$WORK/w_e.txt"; then
    printf '%s\tok\n' "$rel" >> "$WHOLE"
    awk -v rel="$rel" '/^carried: / { m = substr($0, 10); gsub(/[0-9]+/, "N", m); print rel "\t" substr(m, 1, 140) }' "$WORK/w_o.txt" >> "$CARRIED"
  else
    msg=$(head -n 1 "$WORK/w_e.txt" | awk '{ gsub(/\/[^ :]*\//, "<path>/"); gsub(/[0-9]+/, "N"); print substr($0, 1, 140) }')
    printf '%s\tfail\t%s\n' "$rel" "$msg" >> "$WHOLE"
  fi
done
whole_total=$(wc -l < "$WHOLE" | tr -d ' ')
whole_pass=$(awk -F'\t' '$2 == "ok"' "$WHOLE" | wc -l | tr -d ' ')
carried_files=$(cut -f1 "$CARRIED" | sort -u | wc -l | tr -d ' ')
clean_pass=$((whole_pass - carried_files))
echo "  whole program: $whole_pass of $whole_total files complete the port's declarations pass"
echo "    with no refusal carried: $clean_pass; with at least one refusal carried past in total mode: $carried_files"
echo "  failure table by first message:"
awk -F'\t' '$2 == "fail" { print $3 }' "$WHOLE" | sort | uniq -c | sort -rn | head -25 | awk '{ print "    " $0 }'
echo "  refusals carried past in total mode, by message (occurrences, message):"
cut -f2 "$CARRIED" | sort | uniq -c | sort -rn | head -25 | awk '{ print "    " $0 }'
WHOLE_FLOOR_FILE="$REPO/bench/selfhost_whole_program.floor"
whole_floor=$(awk '/^complete/ { print $2 }' "$WHOLE_FLOOR_FILE" 2>/dev/null)
clean_floor=$(awk '/^clean/ { print $2 }' "$WHOLE_FLOOR_FILE" 2>/dev/null)
whole_floor=${whole_floor:-0}
clean_floor=${clean_floor:-0}
if [ "$whole_pass" -lt "$whole_floor" ] || [ "$clean_pass" -lt "$clean_floor" ]; then
  echo "  WHOLE PROGRAM BELOW FLOOR: complete $whole_pass (floor $whole_floor), clean $clean_pass (floor $clean_floor). A regression: restore the declaration or lower nothing."
  status=1
elif [ "$whole_pass" -gt "$whole_floor" ] || [ "$clean_pass" -gt "$clean_floor" ]; then
  if [ "$RAISE" = 1 ]; then
    printf 'complete %s\nclean %s\n' "$whole_pass" "$clean_pass" > "$WHOLE_FLOOR_FILE"
    echo "  whole-program floors raised: complete $whole_pass, clean $clean_pass"
  else
    echo "  WHOLE PROGRAM RAISE THE FLOOR: complete $whole_pass (floor $whole_floor), clean $clean_pass (floor $clean_floor) (SEMDECL_RAISE=1)"
    status=1
  fi
fi

echo
echo "== 4. Checking each file against its committed floor"
# verdicts [results] [verdicts] [floor file]: one verdict row per measured file.
verdicts() {
awk -F'\t' -v floorfile="${3:-$FLOOR_FILE}" -v refusalfile="$REPO/bench/selfhost_semantic_declarations.refusals" -v host="$HOST_OS" '
  BEGIN {
    while ((getline line < floorfile) > 0) {
      if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) continue
      split(line, a, /[ \t]+/)
      floor[a[1]] = a[2] + 0
    }
    while ((getline line < refusalfile) > 0) {
      if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) continue
      split(line, r, /[ \t]+/)
      known[r[1]] = 1
    }
  }
  {
    corpus = $1; rel = $2; nodes = $3 + 0; matched = $4 + 0; note = $5
    key = rel
    if ((rel "@" host) in floor) key = rel "@" host
    if (note ~ /^ORACLE/) verdict = "ORACLE"
    else if (note ~ /^PORT/ && !(rel in known)) verdict = "PORT"
    else if (note !~ /^PORT/ && (rel in known)) verdict = "STALE REFUSAL"
    else if (!(key in floor)) verdict = "NO FLOOR"
    else if (matched < floor[key] && nodes > 0 && matched == nodes) verdict = "FILE SHRANK"
    else if (matched < floor[key]) verdict = "BELOW FLOOR"
    else if (matched > floor[key]) verdict = "RAISE THE FLOOR"
    else verdict = "ok"
    fl = (key in floor) ? floor[key] : "-"
    printf "%s\t%s\t%s\t%d\t%d\t%s\t%s\t%s\n", verdict, corpus, rel, nodes, matched, \
      (nodes > 0 ? sprintf("%.1f%%", 100 * matched / nodes) : "n/a"), fl, note
  }' "${1:-$RESULTS}" > "${2:-$VERDICTS}"
}
verdicts

# write_floor <verdicts> <floor file>: the floor written up to the measured counts. A FILE SHRANK row is written down to
# its file's own count, with a note.
write_floor() {
  "$PY" - "$1" "$2" "$HOST_OS" <<'PY'
import sys
verdicts, floor_path, host = sys.argv[1], sys.argv[2], sys.argv[3]
floor = {}
# A comment line below the two-line header is a note on the row that follows it
# (which platform arm a host-specific row is for), and is written back with it.
notes = {}
pending = []
try:
    for number, line in enumerate(open(floor_path, encoding="utf-8")):
        if line.startswith("#"):
            if number >= 2:
                pending.append(line)
        elif line.strip():
            path, count = line.split()
            floor[path] = int(count)
            if pending:
                notes[path] = pending
                pending = []
except FileNotFoundError:
    pass
raised = 0
shrunk = 0
SHRANK = "# file shrank: "
for line in open(verdicts, encoding="utf-8"):
    cols = line.rstrip("\n").split("\t")
    verdict, rel, matched = cols[0], cols[2], int(cols[4])
    if verdict in ("BELOW FLOOR", "ORACLE", "PORT", "STALE REFUSAL"):
        continue
    key = f"{rel}@{host}" if f"{rel}@{host}" in floor else rel
    old = floor.get(key, 0)
    if verdict == "FILE SHRANK":
        # The file holds fewer declarations than the row says and the port agrees with every one: the row follows the file.
        floor[key] = matched
        kept = [note for note in notes.get(key, []) if not note.startswith(SHRANK)]
        notes[key] = kept + [f"{SHRANK}the file holds {matched} declarations and every one agrees; this row was {old} while the file held more\n"]
        shrunk += 1
    elif matched > old:
        floor[key] = matched
        raised += 1
    elif key not in floor:
        floor[key] = old
with open(floor_path, "w", encoding="utf-8", newline="\n") as out:
    out.write("# semantic declaration floors: <repo-relative file> <agreeing declarations>, and <repo-relative file>@<host>\n")
    out.write("# <agreeing declarations> for a file a host measures differently (its platform arms are other code). A count may only rise; a row above what its file now holds, every declaration agreeing, is written down to the file and noted (file shrank). Raise with: SEMDECL_RAISE=1 bash bench/selfhost_semantic_declarations_exercise.sh\n")
    for rel in sorted(floor):
        for note in notes.get(rel, []):
            out.write(note)
        out.write(f"{rel} {floor[rel]}\n")
    for note in pending:
        out.write(note)
print(f"  floor written: {len(floor)} entries, {raised} raised" + (f", {shrunk} written down to a file that shrank" if shrunk else ""))
PY
}

# gate_fails <verdicts> <raise 0|1>: how many rows fail the gate. The raise command rewrites the verdicts from the floor
# it wrote, so after it only what it cannot settle is left.
gate_fails() {
  if [ "$2" = 1 ]; then
    awk -F'\t' '$1 == "BELOW FLOOR" || $1 == "FILE SHRANK" || $1 == "ORACLE" || $1 == "PORT" || $1 == "STALE REFUSAL"' "$1" | wc -l | tr -d ' '
  else
    awk -F'\t' '$1 == "BELOW FLOOR" || $1 == "FILE SHRANK" || $1 == "RAISE THE FLOOR" || $1 == "NO FLOOR" || $1 == "ORACLE" || $1 == "PORT" || $1 == "STALE REFUSAL"' "$1" | wc -l | tr -d ' '
  fi
}

if [ "$RAISE" = 1 ]; then
  write_floor "$(native_path "$VERDICTS")" "$(native_path "$FLOOR_FILE")"
  verdicts
fi
fails=$(gate_fails "$VERDICTS" "$RAISE")
awk -F'\t' '
  $1 == "BELOW FLOOR"     { printf "  BELOW FLOOR: %s matched %s, floor %s. A regression: restore the declaration or lower nothing.\n", $3, $5, $7 }
  $1 == "FILE SHRANK"     { printf "  FILE SHRANK: %s holds %s declarations and the port agrees with every one; its floor says %s. The file lost declarations: write the row down to the file (SEMDECL_RAISE=1).\n", $3, $4, $7 }
  $1 == "RAISE THE FLOOR" { printf "  RAISE THE FLOOR: %s matched %s, floor %s. Raise the floor in bench/selfhost_semantic_declarations.floor (SEMDECL_RAISE=1).\n", $3, $5, $7 }
  $1 == "NO FLOOR"        { printf "  NO FLOOR: %s has no floor entry. Add it (SEMDECL_RAISE=1).\n", $3 }
  $1 == "ORACLE"          { printf "  ORACLE FAILED: %s: %s\n", $3, $8 }
  $1 == "PORT"            { printf "  PORT FAILED: %s: %s (a file the port refuses is listed with its reason in bench/selfhost_semantic_declarations.refusals)\n", $3, $8 }
  $1 == "STALE REFUSAL"   { printf "  STALE REFUSAL: %s is listed in bench/selfhost_semantic_declarations.refusals and the port no longer refuses it. Remove its row.\n", $3 }
' "$VERDICTS"
while IFS= read -r rel; do
  echo "  Declaration differences for $rel (first 20 lines; < oracle, > port):"
  if [ "$rel" = "<initial>" ]; then
    "$ORACLE" --initial > "$WORK/below_o.txt" 2>&1
    "$PORT" --initial > "$WORK/below_p.txt" 2>&1
  else
    "$ORACLE" "$REPO_NATIVE/$rel" > "$WORK/below_o.txt" 2>&1
    "$PORT" "$REPO_NATIVE/$rel" > "$WORK/below_p.txt" 2>&1
  fi
  diff "$WORK/below_o.txt" "$WORK/below_p.txt" | head -n 20
done < <(awk -F'\t' '$1 == "BELOW FLOOR" { print $3 }' "$VERDICTS")
echo "  $fails file(s) below or missing their floor"
if [ "$fails" -gt 0 ]; then
  status=1
fi

echo
echo "== 4b. A row above what its file holds: FILE SHRANK when every declaration agrees, BELOW FLOOR otherwise"
SHR_RESULTS="$WORK/shrank_results.tsv"
SHR_VERDICTS="$WORK/shrank_verdicts.tsv"
SHR_FLOOR="$WORK/shrank.floor"
# Four invented files: one that lost a declaration and agrees on all it holds, one the port lost a declaration of, one
# with nothing left (settled by hand, never automatically), and one at its floor.
printf 'compiler\tshrank/all_agree.iyi\t25\t25\t\ncompiler\tshrank/one_lost.iyi\t26\t25\t\ncompiler\tshrank/emptied.iyi\t0\t0\t\ncompiler\tshrank/steady.iyi\t25\t25\t\n' > "$SHR_RESULTS"
printf '# header\n# header\nshrank/all_agree.iyi 26\nshrank/emptied.iyi 3\nshrank/one_lost.iyi 26\nshrank/steady.iyi 25\n' > "$SHR_FLOOR"
verdicts "$SHR_RESULTS" "$SHR_VERDICTS" "$SHR_FLOOR"
shr_got=$(awk -F'\t' '{ printf "%s=%s; ", $3, $1 }' "$SHR_VERDICTS")
shr_want="shrank/all_agree.iyi=FILE SHRANK; shrank/one_lost.iyi=BELOW FLOOR; shrank/emptied.iyi=BELOW FLOOR; shrank/steady.iyi=ok; "
shr_plain=$(gate_fails "$SHR_VERDICTS" 0)
if [ "$shr_got" = "$shr_want" ] && [ "$shr_plain" = 3 ]; then
  echo "  verdicts: a file holding 25, all agreeing, under a floor of 26 is FILE SHRANK; 25 of 26 agreeing is BELOW FLOOR; a file with nothing left is BELOW FLOOR; all three fail a plain run"
else
  echo "  FAILED: verdicts were [$shr_got], expected [$shr_want]; rows failing a plain run $shr_plain, expected 3"
  status=1
fi
write_floor "$(native_path "$SHR_VERDICTS")" "$(native_path "$SHR_FLOOR")" > "$WORK/shrank_write.log" 2>&1
shr_rows=$(awk '!/^#/ { printf "%s=%s; ", $1, $2 }' "$SHR_FLOOR")
shr_rows_want="shrank/all_agree.iyi=25; shrank/emptied.iyi=3; shrank/one_lost.iyi=26; shrank/steady.iyi=25; "
shr_noted=$(awk '{ if ($1 == "shrank/all_agree.iyi") print (note ? 1 : 0); note = ($0 ~ /^# file shrank: /) }' "$SHR_FLOOR")
shr_notes=$(awk '/^# file shrank: / { n++ } END { print n + 0 }' "$SHR_FLOOR")
if [ "$shr_rows" = "$shr_rows_want" ] && [ "$shr_noted" = 1 ] && [ "$shr_notes" = 1 ]; then
  echo "  the raise command writes only the shrunken file's row down (26 -> 25) and notes it; the row the port fell below stays 26"
else
  echo "  FAILED: rows after the raise command were [$shr_rows], expected [$shr_rows_want]; shrink notes $shr_notes, on the row $shr_noted"
  cat "$WORK/shrank_write.log"
  status=1
fi

echo
echo "== 5. Per-file declaration parity: oracle declarations, port agreeing, fraction, floor"
printf '  %-16s %-46s %7s %8s %8s %7s  %s\n' verdict file decls agree fraction floor note
awk -F'\t' '{
  printf "  %-16s %-46s %7s %8s %8s %7s  %s\n", $1, $3, $4, $5, $6, $7, substr($8, 1, 100)
}' "$VERDICTS"

echo
echo "== 6. Corpus totals"
awk -F'\t' '
  {
    nodes[$1] += $3; matched[$1] += $4; count[$1] += 1
    if ($5 ~ /^ORACLE/) oracle[$1] += 1
    if ($5 ~ /^PORT/) port[$1] += 1
    total_nodes += $3; total_matched += $4; total_files += 1
    if ($5 ~ /^ORACLE/) total_oracle += 1
    if ($5 ~ /^PORT/) total_port += 1
  }
  END {
    n = 0
    for (k in nodes) keys[++n] = k
    for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (keys[j] < keys[i]) { t = keys[i]; keys[i] = keys[j]; keys[j] = t }
    for (i = 1; i <= n; i++) {
      k = keys[i]
      printf "  %-10s files %4d  oracle-failed %3d  port-failed %4d  oracle declarations %7d  agreeing %7d  fraction %6.2f%%\n", \
        k, count[k], oracle[k] + 0, port[k] + 0, nodes[k], matched[k], (nodes[k] ? 100 * matched[k] / nodes[k] : 0)
    }
    printf "  %-10s files %4d  oracle-failed %3d  port-failed %4d  oracle declarations %7d  agreeing %7d  fraction %6.2f%%\n", \
      "ALL", total_files, total_oracle + 0, total_port + 0, total_nodes, total_matched, (total_nodes ? 100 * total_matched / total_nodes : 0)
  }' "$RESULTS"

_decl_difference() {
  diff -u "$1" "$2" | awk '
    NR > 2 && /^-/ && !a { oracle = substr($0, 2); a = 1 }
    NR > 2 && /^\+/ && !b { mutant = substr($0, 2); b = 1 }
    END { printf "oracle [%s]; mutant [%s]", a ? oracle : "<absent>", b ? mutant : "<absent>" }
  '
}

# The precondition establishes baseline parity for each input in this scan.
# _decl_outcome <input> <oracle> <status> <output> <stderr> [<via> <message-ERE>]
# A difference or named refusal returns 1; other deaths are remembered, not caught.
DECL_DIED=""
_decl_outcome() {
  if [ "$3" -eq 0 ]; then
    cmp -s "$2" "$4" && return 0
    echo "decisive: $1: the declarations differ from the oracle's: $(_decl_difference "$2" "$4")"
    return 1
  fi
  if port_refusal "$3" "$5" || { [ -n "${6:-}" ] && expected_refusal "$3" "$5" "$6" "${7:-}"; }; then
    echo "decisive: $1: refused, though the unmutated driver dumps it as the oracle does: $(refusal_note "$3" "$5")"
    return 1
  fi
  [ -n "$DECL_DIED" ] || DECL_DIED="$1: $(refusal_note "$3" "$5")"
  return 0
}

check_decl_fixtures_diverge() {
  local probe="$WORK/mut_port$EXE" rc fixture rel oracle_mode port_mode
  DECL_DIED=""
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  for fixture in "$REPO"/bench/fixtures/semdecl_*.iyi "$REPO"/bench/fixtures/semdecl_*/*.iyi "$REPO"/bench/fixtures/semdecl_*/*/*.iyi; do
    rel="${fixture#$REPO/}"
    oracle_mode=""
    port_mode=""
    case "$(basename "$fixture")" in
      semdecl_ivar_typed_*) oracle_mode="--typed"; port_mode="--typed" ;;
    esac
    "$ORACLE" $oracle_mode "$REPO_NATIVE/$rel" > "$WORK/mut_o.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle failed on $rel"; return 0; }
    "$probe" $port_mode "$REPO_NATIVE/$rel" > "$WORK/mut_p.txt" 2> "$WORK/mut_p.err"
    rc=$?
    _decl_outcome "$rel" "$WORK/mut_o.txt" "$rc" "$WORK/mut_p.txt" "$WORK/mut_p.err" "$@" || return 1
  done
  "$ORACLE" --chain "$REPO_NATIVE/bench/fixtures/semdecl_prelude_chain.iyi" > "$WORK/mut_co.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle failed on the prelude chain"; return 0; }
  "$probe" --chain "$REPO_NATIVE/bench/fixtures/semdecl_prelude_chain.iyi" > "$WORK/mut_cp.txt" 2> "$WORK/mut_cp.err"
  rc=$?
  _decl_outcome "the prelude chain" "$WORK/mut_co.txt" "$rc" "$WORK/mut_cp.txt" "$WORK/mut_cp.err" "$@" || return 1
  [ -z "$DECL_DIED" ] || echo "INVALID MUTANT: no input told the mutant apart, and it died on $DECL_DIED"
  return 0
}

# This fixture is also covered by the baseline parity precondition.
check_reopen_superclass_diverge() {
  local probe="$WORK/mut_reopen_port$EXE" rel="bench/fixtures/semdecl_reopen_superclass.iyi" rc
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$ORACLE" "$REPO_NATIVE/$rel" > "$WORK/mut_ro.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle failed on $rel"; return 0; }
  "$probe" "$REPO_NATIVE/$rel" > "$WORK/mut_rp.txt" 2> "$WORK/mut_rp.err"
  rc=$?
  DECL_DIED=""
  _decl_outcome "$rel" "$WORK/mut_ro.txt" "$rc" "$WORK/mut_rp.txt" "$WORK/mut_rp.err" || return 1
  [ -z "$DECL_DIED" ] || echo "INVALID MUTANT: the mutant died on $DECL_DIED"
  return 0
}

# The overloads the oracle keeps of each pair in this one fixture: the later of two that
# are each as strict as the other. A mutant that keeps both, or the other one, differs here.
check_overload_equivalent_diverge() {
  local probe="$WORK/mut_overload_port$EXE" rel="bench/fixtures/semdecl_overload_equivalent.iyi" rc
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$ORACLE" "$REPO_NATIVE/$rel" > "$WORK/mut_vo.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle failed on $rel"; return 0; }
  "$probe" "$REPO_NATIVE/$rel" > "$WORK/mut_vp.txt" 2> "$WORK/mut_vp.err"
  rc=$?
  DECL_DIED=""
  _decl_outcome "$rel" "$WORK/mut_vo.txt" "$rc" "$WORK/mut_vp.txt" "$WORK/mut_vp.err" || return 1
  [ -z "$DECL_DIED" ] || echo "INVALID MUTANT: the mutant died on $DECL_DIED"
  return 0
}

check_lib_types_diverge() {
  # Compare the lib fun pin after a successful mutant build.
  local probe="$WORK/mut_lib_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  # A generic type left uninstantiated is a bare `Pointer` the prelude's own `@buffer : Pointer(T)` cannot be (the guess pass's
  # check_cant_use_types): the mutant driver refuses with that sentence and that is a catch.
  "$probe" --lib-types "$REPO_NATIVE/bench/fixtures/semdecl_lib_types.iyi" > "$WORK/mut_lt_all.txt" 2> "$WORK/mut_lt.err" || {
    if grep -q "can't use Pointer as the type of instance variable '@buffer' of Array" "$WORK/mut_lt.err"; then
      echo "decisive: semdecl_lib_types.iyi: the mutant driver refuses the prelude: $(head -n 1 "$WORK/mut_lt.err")"
      return 1
    fi
    # Since the union members are checked as the lookup stores them (a bare generic, `Proc(*T, R)`, is no union member),
    # the same mutant is refused earlier, at the first prelude union that names a generic.
    if grep -q "^iyi: panic: can't use [A-Za-z(), *]* in unions yet, use a more specific type" "$WORK/mut_lt.err"; then
      echo "decisive: semdecl_lib_types.iyi: the mutant driver refuses the prelude: $(head -n 1 "$WORK/mut_lt.err")"
      return 1
    fi
    echo "INVALID MUTANT: declaration driver failed"
    return 0
  }
  awk '/^lib LibTypes\./' "$WORK/mut_lt_all.txt" > "$WORK/mut_lt.txt"
  cmp -s "$WORK/mut_lt.txt" "$lib_types_expected" || return 1
  return 0
}
check_enum_primitives_diverge() {
  local probe="$WORK/mut_enum_primitives_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --enum-primitives "$REPO_NATIVE/bench/fixtures/semdecl_enum_primitives.iyi" > "$WORK/mut_enum_primitives" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  cmp -s "$WORK/mut_enum_primitives" "$WORK/enum_primitive_oracle"
}
check_enum_annotations_diverge() {
  local probe="$WORK/mut_enum_annotations_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --enum-annotations "$REPO_NATIVE/bench/fixtures/semdecl_enum_annotations.iyi" > "$WORK/mut_enum_annotations" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  cmp -s "$WORK/mut_enum_annotations" "$WORK/enum_annotations_oracle"
}
# The define fixture dumped by a mutant driver, with and without the define, against the oracle's dump.
check_define_flags_diverge() {
  local probe="$WORK/mut_flags_port$EXE" rc defines
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  DECL_DIED=""
  for defines in "" "semdecl_probe"; do
    IYI_DECLARATION_FLAGS="$defines" "$ORACLE" "$flag_fixture" > "$WORK/mut_fo.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle failed on the define fixture"; return 0; }
    IYI_DECLARATION_FLAGS="$defines" "$probe" "$flag_fixture" > "$WORK/mut_fp.txt" 2> "$WORK/mut_fp.err"
    rc=$?
    _decl_outcome "the define fixture with defines '$defines'" "$WORK/mut_fo.txt" "$rc" "$WORK/mut_fp.txt" "$WORK/mut_fp.err" || return 1
  done
  [ -z "$DECL_DIED" ] || echo "INVALID MUTANT: the mutant died on $DECL_DIED"
  return 0
}
check_lib_starstar_diverge() {
  local probe="$WORK/mut_lib_starstar_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --lib-types "$REPO_NATIVE/bench/fixtures/semdecl_lib_starstar.iyi" > "$WORK/mut_lib_starstar_all" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  awk '/^lib LibBytes\./' "$WORK/mut_lib_starstar_all" > "$WORK/mut_lib_starstar"
  cmp -s "$WORK/mut_lib_starstar" "$WORK/lib_starstar_oracle"
}
check_classvar_generic_diverge() {
  local probe="$WORK/mut_classvar_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  if "$probe" --classvar-generic "$REPO_NATIVE/bench/fixtures/semdecl_classvar_generic.iyi" > "$WORK/mut_classvar" 2>&1; then
    return 0
  fi
  if grep -Eq 'resolver lost generic arguments|pointer lost its argument|nilable pointer lost its argument' "$WORK/mut_classvar"; then
    return 1
  fi
  echo "INVALID MUTANT: class variable driver failed without the expected assertion"
  cat "$WORK/mut_classvar"
  return 0
}
check_enum_member_type_diverge() {
  local probe="$WORK/mut_enum_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --enum-member-type "$REPO_NATIVE/bench/fixtures/semdecl_enum_member_type.iyi" > "$WORK/mut_enum_type" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  cmp -s "$WORK/mut_enum_type" "$enum_type_expected"
}
check_primitive_annotations_diverge() {
  local probe="$WORK/mut_primitive_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --primitive-annotations "$REPO_NATIVE/bench/fixtures/semdecl_primitive_annotations.iyi" > "$WORK/mut_primitive" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  cmp -s "$WORK/mut_primitive" "$WORK/primitive_expected"
}
check_virtual_subtype_diverge() {
  local probe="$WORK/mut_virtual_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --virtual-subtype "$REPO_NATIVE/bench/fixtures/semdecl_virtual_subtype.iyi" > "$WORK/mut_virtual" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  cmp -s "$WORK/mut_virtual" "$WORK/virtual_oracle"
}
check_def_owner_diverge() {
  local probe="$WORK/mut_owner_port$EXE" rc
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --def-owner "$REPO_NATIVE/bench/fixtures/semdecl_def_owner.iyi" > "$WORK/mut_owner" 2> "$WORK/mut_owner.err"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "INVALID MUTANT: definition owner driver failed: $(refusal_note "$rc" "$WORK/mut_owner.err")"
    return 0
  fi
  cmp -s "$WORK/mut_owner" "$WORK/owner_oracle" || { echo "decisive: semdecl_def_owner.iyi: the definition owners differ: $(_decl_difference "$WORK/owner_oracle" "$WORK/mut_owner")"; return 1; }
  return 0
}


check_const_facts_diverge() {
  # Compare the constant-facts pin after a successful mutant build.
  local probe="$WORK/mut_const_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --const-facts "$REPO_NATIVE/bench/fixtures/semdecl_const_facts.iyi" > "$WORK/mut_cf_all.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration driver failed"; return 0; }
  awk '/^(const (A|B|C) |predef |cvar )/' "$WORK/mut_cf_all.txt" > "$WORK/mut_cf.txt"
  cmp -s "$WORK/mut_cf.txt" "$const_facts_expected" || return 1
  return 0
}

check_pins_diverge() {
  local probe="$WORK/mut_pin_port$EXE" rc
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --total-typed "$REPO_NATIVE/bench/fixtures/total_unresolved_superclass.iyi" > "$WORK/mut_tt.txt" 2> "$WORK/mut_tt.err"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$#" -eq 2 ] && expected_refusal "$rc" "$WORK/mut_tt.err" "$1" "$2"; then
      echo "decisive: total_unresolved_superclass.iyi: the total-mode load refused: $(refusal_note "$rc" "$WORK/mut_tt.err")"
      return 1
    fi
    echo "INVALID MUTANT: the total-mode load died: $(refusal_note "$rc" "$WORK/mut_tt.err")"
    return 0
  fi
  cmp -s "$WORK/mut_tt.txt" "$total_typed_expected" || { echo "decisive: total_unresolved_superclass.iyi: the total-mode output differs from the pin"; return 1; }
  "$probe" --scope-lookup "$REPO_NATIVE/bench/fixtures/semdecl_metaclass_scope.iyi" Lock HELD > "$WORK/mut_sl.txt" 2> "$WORK/mut_sl.err"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "INVALID MUTANT: the metaclass scope lookup died: $(refusal_note "$rc" "$WORK/mut_sl.err")"
    return 0
  fi
  cmp -s "$WORK/mut_sl.txt" "$scope_expected" || { echo "decisive: semdecl_metaclass_scope.iyi: the metaclass scope lookup differs from the pin"; return 1; }
  return 0
}

check_link_annotations_diverge() {
  local probe="$WORK/mut_link_port$EXE" rc
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$probe" --link-annotations "$REPO_NATIVE/bench/fixtures/semdecl_link_annotations.iyi" > "$WORK/mut_la_all.txt" 2> "$WORK/mut_la.err"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$#" -eq 2 ] && expected_refusal "$rc" "$WORK/mut_la.err" "$1" "$2"; then
      echo "decisive: semdecl_link_annotations.iyi: the link annotation load refused: $(refusal_note "$rc" "$WORK/mut_la.err")"
      return 1
    fi
    echo "INVALID MUTANT: the link annotation load died: $(refusal_note "$rc" "$WORK/mut_la.err")"
    return 0
  fi
  awk '/^link /' "$WORK/mut_la_all.txt" > "$WORK/mut_la.txt"
  cmp -s "$WORK/mut_la.txt" "$link_annotations_expected" || { echo "decisive: semdecl_link_annotations.iyi: the link records differ from the pin"; return 1; }
  return 0
}
check_reresolve_diverge() {
  local probe="$WORK/mut_reresolve_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  "$ORACLE" --typed "$REPO_NATIVE/bench/fixtures/semdecl_ivar_typed_generic.iyi" > "$WORK/mut_rro.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  "$probe" --typed-reresolve "$REPO_NATIVE/bench/fixtures/semdecl_ivar_typed_generic.iyi" > "$WORK/mut_rrp.txt" 2>/dev/null || { echo "INVALID MUTANT: declaration oracle or driver failed"; return 0; }
  cmp -s "$WORK/mut_rro.txt" "$WORK/mut_rrp.txt" || return 1
  return 0
}

check_deep_chain_unbounded() {
  # The mutant is caught by the bound, not by its dump: it prints what the port prints, later.
  local probe="$WORK/mut_deep_port$EXE"
  "$IYI" build -o "$(native_path "$probe")" "$REPO_NATIVE/bench/selfhost_semantic_declarations_exercise.iyi" > "$WORK/mut_build.log" 2>&1 || { echo "INVALID MUTANT: declaration driver did not build"; cat "$WORK/mut_build.log"; return 0; }
  bounded_run "$DEEP_CHAIN_SECONDS" "$probe" "$WORK/mut_deep" "$DEEP_CHAIN"
  case $? in
    0) ;;
    1) echo "decisive: deep_class_chain.iyi: the declaration pass did not end within $DEEP_CHAIN_SECONDS seconds"; return 1 ;;
    *) echo "INVALID MUTANT: the bounded run could not be observed"; return 0 ;;
  esac
  bounded_run "$DEEP_CHAIN_SECONDS" "$probe" "$WORK/mut_walks" --variable-walks "$DEEP_CHAIN"
  case $? in
    0) return 0 ;;
    1) echo "decisive: deep_class_chain.iyi: the variable walks did not end within $DEEP_CHAIN_SECONDS seconds"; return 1 ;;
    *) echo "INVALID MUTANT: the bounded run of the variable walks could not be observed"; return 0 ;;
  esac
}

echo "== 6b. A -D define reaches the port's enum body conditions"
flag_fixture="$REPO_NATIVE/bench/fixtures/semdecl_define_flags.iyi"
flag_bad=0
for defines in "" "semdecl_probe"; do
  tag="${defines:-none}"
  if ! IYI_DECLARATION_FLAGS="$defines" "$ORACLE" "$flag_fixture" > "$WORK/flag_o_$tag.txt" 2> "$WORK/flag_oe.txt"; then
    echo "  oracle refused the define fixture: $(head -n 1 "$WORK/flag_oe.txt")"; flag_bad=1; continue
  fi
  if ! IYI_DECLARATION_FLAGS="$defines" "$PORT" "$flag_fixture" > "$WORK/flag_p_$tag.txt" 2> "$WORK/flag_pe.txt"; then
    echo "  port refused the define fixture with defines '$tag': $(head -n 1 "$WORK/flag_pe.txt")"; flag_bad=1; continue
  fi
  if cmp -s "$WORK/flag_o_$tag.txt" "$WORK/flag_p_$tag.txt"; then
    echo "  defines '$tag': port and oracle dump identically"
  else
    echo "  defines '$tag': port and oracle DIVERGED"; diff "$WORK/flag_o_$tag.txt" "$WORK/flag_p_$tag.txt" | head -n 10; flag_bad=1
  fi
done
if [ "$flag_bad" -eq 0 ] && cmp -s "$WORK/flag_o_none.txt" "$WORK/flag_o_semdecl_probe.txt"; then
  echo "  the define changes nothing in the oracle's dump: the fixture proves nothing"; flag_bad=1
fi
[ "$flag_bad" -eq 0 ] || status=1

echo
echo "== 7. Mutation proofs: patches to the port's declaration pass the fixtures must catch"
echo
MUT_SEM="$REPO/src/compiler/semantic/top_level.iyi"
MUT_IVARS="$REPO/src/compiler/semantic/instance_vars.iyi"
MUTATIONS_RUN=0
# A mutation proof means something only against a baseline the fixtures and the prelude
# chains already agree on: a fixture the oracle rejects fails every patched run and would
# count as a catch.
if [ "$fixture_bad" -ne 0 ] || [ "$link_oracle_ok" -ne 1 ] || ! grep -qx 'class variable generic arguments retained' "$WORK/classvar_result" || ! cmp -s "$WORK/enum_primitive_oracle" "$WORK/enum_primitive_port" || ! cmp -s "$WORK/owner_oracle" "$WORK/owner_port" || ! cmp -s "$WORK/virtual_oracle" "$WORK/virtual_port" || ! cmp -s "$WORK/primitive_actual" "$WORK/primitive_expected" || ! cmp -s "$WORK/enum_type_actual" "$enum_type_expected" || ! cmp -s "$WORK/chain_o.txt" "$WORK/chain_p.txt" || [ ! -s "$WORK/chain_o.txt" ] || ! cmp -s "$WORK/lt_pin.txt" "$lib_types_expected" || ! cmp -s "$WORK/cf_pin.txt" "$const_facts_expected" || ! cmp -s "$WORK/la_pin.txt" "$link_annotations_expected" || ! cmp -s "$WORK/tt_p.txt" "$total_typed_expected" || ! cmp -s "$WORK/sl_p.txt" "$scope_expected" || ! cmp -s "$WORK/rr_o.txt" "$WORK/rr_p.txt"; then
  echo "  mutation proofs not run: the fixtures or the prelude chains do not agree with the oracle"
  status=1
else

prove_mutation "imported class variables resolve eagerly" "$MUT_SEM" \
  "if @imported_unit || @defer_class_vars" \
  "if @defer_class_vars" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation_all "struct default superclass switches to Reference" "$MUT_SEM" \
  "superclass = node.struct ? @program.struct_type : @program.reference_type" \
  "superclass = @program.reference_type" \
  -- check_decl_fixtures_diverge src/compiler/semantic/top_level.iyi "^can't make struct '[^']*' inherit class 'Reference'\$" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "enum members start numbering at one instead of zero" "$MUT_SEM" \
  "value = MathValue.new(@enum_flags ? 1_u128 : 0_u128, kind)" \
  "value = MathValue.new(@enum_flags ? 1_u128 : 1_u128, kind)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "method visibility defaults to private instead of public" "$MUT_SEM" \
  "node.visibility = Visibility::Public" \
  "node.visibility = Visibility::Private" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "module path segments keep their written case" "$MUT_SEM" \
  "made = NonGenericModuleType.new(@program, container, name)" \
  "made = NonGenericModuleType.new(@program, container, name.downcase)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a public initialize's generated new is private" "$MUT_SEM" \
  "new_def.visibility = node.visibility" \
  "new_def.visibility = Visibility::Private" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "generated new drops the initialize arguments" "$MUT_SEM" \
  "new_def = Def.new(\"new\", node.args.map { |a| a.clone.as(Arg) }, Nop.new)" \
  "new_def = Def.new(\"new\", [] of Arg, Nop.new)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "lib fun records its own name as the real name" "$MUT_SEM" \
  "real = node.real_name || node.name" \
  "real = node.name" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "lib fun drops its varargs flag" "$MUT_SEM" \
  "record = LibFun.new(node.name, real, arg_names, node.varargs, node.return_type)" \
  "record = LibFun.new(node.name, real, arg_names, false, node.return_type)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "guessed instance variables lose their defining file's imports" "$MUT_IVARS" \
  '    program.current_imports = body.imports
    owner = owner_guesses_for(owners, body.type)' \
  '    program.current_imports = saved_imports
    owner = owner_guesses_for(owners, body.type)' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
# The restrictions augmenter reads each body under its own imports and puts the program's back. No fixture tells that
# restore apart any more: an alias a later declaration resolves is read with the imports of the file that wrote it
# (definition_typing.iyi), so semdecl_shadow_builtin (`alias Mine = Array(Int32)` under `import lib::{Array}`) no longer
# reads the imports the augmenter last left, and the mutant that leaves them agrees with the oracle on every fixture and
# on the corpus. Its proof is dropped until a declaration that reads the program's imports directly shows the difference.

prove_mutation "two argument pointer malloc does not infer its element type" "$MUT_IVARS" \
  '    if obj.is_a?(Path) && obj.as(Path).names == ["Pointer"] && node.name == "malloc" && node.args.size == 2' \
  '    if false' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "lib struct takes Reference as its superclass" "$MUT_SEM" \
  "NonGenericClassType.new(@program, @current_type, node.name, @program.struct_type)" \
  "NonGenericClassType.new(@program, @current_type, node.name, @program.reference_type)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation "a class reopened without a superclass takes the reference superclass" "$MUT_SEM" \
  $'      type = cls\n    else\n      created_new_type = true' \
  $'      type = cls\n      created_new_type = node.superclass.nil?\n    else\n      created_new_type = true' \
  -- check_reopen_superclass_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a metaclass takes Class as its parent even when its superclass has a metaclass" "$MUT_SEM" \
  "        @parents << meta_sc" \
  "        @parents << program.types[\"Class\"]" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))

prove_mutation_all "a file's imports are never consulted when a name is looked up" "$MUT_SEM" \
  "        found = imported_type?(first_name)" \
  "        found = nil" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a location-less builtin keeps its name over an import of that name" "$MUT_SEM" \
  "if found.locations.nil?" \
  "if false" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
MUT_DRIVER="$REPO/bench/selfhost_semantic_declarations_exercise.iyi"
prove_mutation "an instance is printed when its generic is declared outside the entry file" "$MUT_DRIVER" \
  "      next unless declared_in?(generic.locations, entry)" \
  "      nil" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a file's own directory is never searched for an import" "$MUT_SEM" \
  "      roots << dir" \
  "      roots << \"/nonexistent-root\"" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "explicit instance variables are recorded in reverse declaration order" "$MUT_IVARS" \
  "        owned.each do |pi|" \
  "        owned.reversed.each do |pi|" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "guessed variables are recorded before explicit variables" "$MUT_IVARS" \
  '      [true, false].each do |explicit_pass|' \
  '      declare_guessed(program, owners, og)
      [true, false].each do |explicit_pass|' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "subclass declarations are processed before superclass guesses" "$MUT_IVARS" \
  '      next unless class_depth(og.owner) == depth' \
  '      next unless class_depth(og.owner) == max_depth - depth' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an initialize argument instance variable is recorded ahead of the class body's" "$MUT_SEM" \
  "@pending_ivars << PendingIvar.new(@current_type, ivar_name, r, nil, true, location: arg.location)" \
  "@pending_ivars.unshift(PendingIvar.new(@current_type, ivar_name, r, nil, true, location: arg.location))" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
# Pending and guessed declarations cover for each other, so dropping either
# is unobservable. Mutate the pending declaration's type instead.
prove_mutation "a typed argument's instance variable takes its restriction type" "$MUT_IVARS" \
  "mv = MetaTypeVar.new(pi.name, arg_type, pi.initializer, pi.location)" \
  "mv = MetaTypeVar.new(pi.name, program.nil_type, pi.initializer, pi.location)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation_all "a declared instance variable keeps its bare type: the virtual type is not taken" "$MUT_SEM" \
  "return hook.virtual_of(resolved)" \
  "return resolved" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an initialize argument instance variable keeps its bare type: the virtual type is not taken" "$MUT_SEM" \
  "@pending_ivars << PendingIvar.new(@current_type, ivar_name, r, nil, true, location: arg.location)" \
  "@pending_ivars << PendingIvar.new(@current_type, ivar_name, r, nil, false, location: arg.location)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "pointer malloc and null calls do not infer instance variable types" "$MUT_IVARS" \
  '    if obj.is_a?(Generic) && (node.name == "malloc" || node.name == "null")' \
  '    if false' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "constructor guesses omit classes with subclasses" "$MUT_IVARS" \
  '        made = guess_lookup(obj)
' \
  '        made = guess_lookup(obj)
        made = nil if made.is_a?(VirtualType)
' -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "typed array literals do not infer instance variable types" "$MUT_IVARS" \
  '    if node.is_a?(ArrayLiteral)' \
  '    if false' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "array literal elements do not infer instance variable types" "$MUT_IVARS" \
  '    element = guess_elements(literal.elements)
    element ? instance_of(@program.types["Array"], [element] of Type) : nil
' \
  '    nil
' -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "generic new calls do not infer instance variable types" "$MUT_IVARS" \
  '      if obj && (obj.is_a?(Path) || obj.is_a?(Generic))
        made' \
  '      if obj && obj.is_a?(Path)
        made' -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic class's guessed instance variables are not declared on the generic" "$MUT_IVARS" \
  "if og.owner.is_a?(NonGenericClassType) || og.owner.is_a?(GenericClassType)" \
  "if og.owner.is_a?(NonGenericClassType)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a call on an instance variable does not infer the variable's type" "$MUT_IVARS" \
  '    receiver = guess_type(obj.as(ASTNode))
' \
  '    receiver = nil.as(Type?)
' -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a call that takes a block is guessed anyway" "$MUT_IVARS" \
  '    return nil if node.block || node.block_arg' \
  '    nil' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an argument whose type is not guessed is taken as Int32" "$MUT_IVARS" \
  '      return nil if found.nil?
      arg_types << found.as(Type)' \
  '      found = @program.int32_type if found.nil?
      arg_types << found.as(Type)' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a call on a union is looked up on its members, not on Value" "$MUT_IVARS" \
  '    if receiver.is_a?(UnionType)' \
  '    if false' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an explicit generic instance variable keeps the unbound generic" "$MUT_IVARS" \
  "  type_node_system(program)" \
  "  nil" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "optional type lookup skips enclosing namespaces" "$MUT_SEM" \
  "      scope = scope.namespace" \
  "      scope = scope.is_a?(SemanticProgram) ? nil : self" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "optional proc notation lookup loses its arguments" "$MUT_SEM" \
  "        return hook.instantiate_type(proc_type, args)" \
  "        return proc_type" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a declared instance variable is not re-resolved once the type system is installed" "$MUT_SEM" \
  "di.owner.instance_vars[di.name] = mv" \
  "nil" \
  -- check_reresolve_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an explicit instance variable is not recorded for re-resolution" "$MUT_IVARS" \
  "program.declared_ivars << DeclaredIvar.new(pi.owner, pi.name, pi.restriction, pi.initializer, pi.virtual, program.current_imports, pi.location)" \
  "nil" \
  -- check_reresolve_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
MUT_TS="$REPO/src/compiler/types/type_system.iyi"
prove_mutation_all "a generic type node resolves to its base once the type system is installed" "$MUT_SEM" \
  "          return hook.instantiate_type(base_type, type_args)" \
  "          return base_type" \
  -- check_lib_types_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "installing the type system leaves the lib fun records unresolved" "$MUT_TS" \
  "    @program.resolve_declared_types" \
  "    nil" \
  -- check_lib_types_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a lib fun's return type is dropped once the type system is installed" "$MUT_SEM" \
  "                  f.resolved_return = found" \
  "                  f.resolved_return = nil" \
  -- check_lib_types_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a constant is never added to the program's constant list" "$MUT_SEM" \
  "      @program.const_initializers << const" \
  "      nil" \
  -- check_const_facts_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a class variable is declared without its owner" "$MUT_SEM" \
  "@current_type.class_vars[cvar_name] = mv" \
  "@current_type.class_vars[cvar_name] = MetaTypeVar.new(cvar_name, decl_type, node.value)" \
  -- check_const_facts_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "the predefined constants are not found by name" "$MUT_SEM" \
  "if name == \"ARGC_UNSAFE\" || name == \"ARGV_UNSAFE\"" \
  "if name == \"NOPE\"" \
  -- check_const_facts_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a named framework argument of a link annotation is refused" "$MUT_SEM" \
  "          elsif na.name == \"framework\"" \
  "          elsif na.name == \"frameworkX\"" \
  -- check_link_annotations_diverge src/compiler/semantic/top_level.iyi "^unknown link argument: 'framework' " || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a positional ldflags argument of a link annotation is refused" "$MUT_SEM" \
  "          elsif i == 1" \
  "          elsif i == 9" \
  -- check_link_annotations_diverge src/compiler/semantic/top_level.iyi "^wrong number of link arguments \(given 2, expected 1\.\.4\)\$" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a lib records only its first link annotation" "$MUT_SEM" \
  "      if ann.path.names.last == \"Link\"" \
  "      if ann.path.names.last == \"Link\" && lib_type.link_annotations.empty?" \
  -- check_link_annotations_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an unresolvable written type raises once the type system is installed, even in total mode" "$MUT_TS" \
  "      raise(message) unless @program.total_mode" \
  "      raise(message)" \
  -- check_pins_diverge src/compiler/types/type_system.iyi "." || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "total mode raises on an unresolved superclass instead of carrying it past" "$MUT_SEM" \
  "      if superclass.is_a?(UnresolvedType) && @program.total_mode" \
  "      if superclass.is_a?(UnresolvedType) && !@program.total_mode" \
  -- check_pins_diverge src/compiler/semantic/top_level.iyi "^<unresolved [^>]*> is not a class, it's a unresolved\$" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a metaclass scope does not look names up in its instance type" "$MUT_SEM" \
  "        return lookup_type_path_any?(path, instance.as(ModuleType), walled)" \
  "        return nil" \
  -- check_pins_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
MUT_TYPES="$REPO/src/compiler/types/types.iyi"
prove_mutation "a printed type argument keeps its virtual wrapper" "$MUT_TYPES" \
  "    return @base_type" \
  "    return self" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a virtual restriction does not accept its base or subclasses" "$MUT_SEM" \
  '    return subtype_of?(target, walk) unless target == other' \
  '    return false unless target == other' \
  -- check_virtual_subtype_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a registered definition loses its defining owner" "$MUT_SEM" \
  '    @program.record_def_owner(a_def, self)' \
  '    nil' \
  -- check_def_owner_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic instance displays a virtual argument without devirtualizing it" "$MUT_TYPES" \
  '    args_strs = @type_args.map { |a| a.devirtualize.arg_full_name }' \
  '    args_strs = @type_args.map { |a| a.arg_full_name }' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic instance's instance variable keeps its type parameter" "$MUT_TYPES" \
  "if replacement = tv_map[type.name]?" \
  "if replacement = tv_map[\"no such parameter\"]?" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic instance's nested generic argument is not rebuilt" "$MUT_TYPES" \
  "return hook.instantiate_type(generic, args)" \
  "return inst" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic instance copies no instance variable the first time" "$MUT_TYPES" \
  "unless (copied = @copied_from[name]?) && copied == source" \
  "if (copied = @copied_from[name]?) && copied == source" \
  -- check_decl_fixtures_diverge || status=1

MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a declared instance variable keeps its alias: the optional path takes the alias itself" "$MUT_SEM" \
  "    resolved = remove_alias(found)" \
  "    resolved = found" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic instance's declared variable keeps its parameter type" "$MUT_TYPES" \
  "            mv = MetaTypeVar.new(name, TypeQueries.replace_type_parameters(source_type, @type_vars), source.initializer)" \
  "            mv = MetaTypeVar.new(name, source_type, source.initializer)" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a nilable pointer prints without its element type" "$MUT_TYPES" \
  'Pointer(#{@element_type.devirtualize.arg_full_name})' \
  'Pointer' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a replaced def is not reachable from the def that replaced it" "$MUT_SEM" \
  "          a_def.previous = old" \
  "          a_def.previous = nil" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a type-variable restriction replaces a prelude def of the same text" "$MUT_SEM" \
  "      return vars.includes?(path.names[0])" \
  "      return false" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an impl's forall name is not renamed to its target's parameter" "$MUT_SEM" \
  '      return Path.new([renamed]).at(node)' \
  '      return node' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an impl's answers are not bound to the trait it includes" "$MUT_SEM" \
  '      next if index < 0' \
  '      next' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a generic owner's own type variable is looked up as a path when overloads are ordered: T and T | String are two overloads" "$MUT_SEM" \
  '        return nil if vars.includes?(path.names[0])' \
  '        return nil if false' \
  -- check_overload_equivalent_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "two overloads each as strict as the other are both kept, and the first one written answers" "$MUT_SEM" \
  '      if DeclarationOrder.equivalent?(a_def, l[at], self, yields)' \
  '      if false' \
  -- check_overload_equivalent_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an external variable's setter is not added" "$MUT_SEM" \
  "    lib_type.funs << setter_fun" \
  "    setter_fun.external_var = false" \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an external variable keeps its uninstantiated type" "$MUT_SEM" \
  '    @external_var_funs.each do |f|' \
  '    ([] of LibFun).each do |f|' \
  -- check_lib_types_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "an enum member loses its enum type" "$MUT_SEM" \
  "    c.enum_value_type = self" \
  "    c.enum_value_type = nil" \
  -- check_enum_member_type_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "only the last annotation is read for a primitive" "$MUT_SEM" \
  $'    @pending_annotations.each do |ann|\n      primitive_body(node, ann)' \
  $'    if ann = @pending_annotations.last?\n      primitive_body(node, ann)' \
  -- check_primitive_annotations_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
if [ "$flag_bad" -eq 0 ]; then
  prove_mutation "an enum body's macro condition ignores the build's defines" "$MUT_SEM" \
    '      return flags.includes?(name)' \
    '      return !flags.includes?(name)' \
    -- check_define_flags_diverge || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
else
  echo "  NOT RUN: the define fixture does not agree with the oracle"
  status=1
fi
prove_mutation "enum host flags select the wrong platform branch" "$MUT_SEM" \
  '    MacroTargetFlags.for_triple(MacroTargetFlags.compile_time_triple, [] of String).includes?(name)' \
  '    !MacroTargetFlags.for_triple(MacroTargetFlags.compile_time_triple, [] of String).includes?(name)' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "enum value loses its base integer result" "$MUT_SEM" \
  '    program.record_primitive_return_type(value_def, @base_type)' \
  '    program.record_primitive_return_type(value_def, self)' \
  -- check_enum_primitives_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
# An enum's base type written as an alias is the integer type it names (semdecl_enum_alias_base): not following the alias
# refuses the fixture, which the oracle declares.
prove_mutation "an enum base type is not looked through an alias" "$MUT_SEM" \
  $'    seen = Set(UInt64).new\n    while found.is_a?(AliasType)' \
  $'    seen = Set(UInt64).new\n    while false' \
  -- check_decl_fixtures_diverge src/compiler/semantic/top_level.iyi "^enum base type must be an integer type\$" || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "class variable generic arguments are not re-resolved" "$MUT_SEM" \
  '    @declared_cvars.each do |dc|' \
  '    ([] of DeclaredIvar).each do |dc|' \
  -- check_classvar_generic_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
prove_mutation "a redeclared external loses its previous link" "$MUT_SEM" \
  '          record.previous = old' \
  '          record.previous = nil' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
if cmp -s "$WORK/enum_annotations_oracle" "$WORK/enum_annotations_port"; then
  prove_mutation "an enum loses its annotation" "$MUT_SEM" \
    '      enum_type.add_annotation(annotation_type.as(AnnotationType), ann)' \
    '      nil' \
    -- check_enum_annotations_diverge || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
else
  echo "  NOT RUN: enum annotation baseline differs"
  status=1
fi
if [ -s "$WORK/lib_starstar_oracle" ] && cmp -s "$WORK/lib_starstar_oracle" "$WORK/lib_starstar_port"; then
  prove_mutation "a nested pointer lib argument loses its resolved type" "$MUT_SEM" \
    '                  resolved_args << found' \
    '                  resolved_args << @program.int32_type' \
    -- check_lib_starstar_diverge || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
else
  echo "  NOT RUN: nested pointer lib signature baseline differs"
  status=1
fi
prove_mutation "a generic alias loses its instantiated arguments" "$MUT_SEM" \
  '      if @value.is_a?(Generic) && @program.merge_hook.nil?' \
  '      if @value.is_a?(Generic)' \
  -- check_decl_fixtures_diverge || status=1
MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
if [ "$deep_chain_ok" -eq 1 ] && [ "$deep_walks_ok" -eq 1 ]; then
  prove_mutation "a variable walk asks a superclass again through its parents" "$MUT_SEM" \
    '      return sc.object_id == parent.object_id' \
    '      return false' \
    -- check_deep_chain_unbounded || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  # One walk at a time: the proof above turns all four back, and the declaration pass alone
  # catches it through the first.
  prove_mutation "lookup_instance_var? asks a superclass again through its parents" "$MUT_SEM" \
    $'      next if walked_superclass?(superclass, p)\n      if iv = p.lookup_instance_var?(var_name)' \
    '      if iv = p.lookup_instance_var?(var_name)' \
    -- check_deep_chain_unbounded || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  prove_mutation "lookup_class_var? asks a superclass again through its parents" "$MUT_SEM" \
    $'      next if walked_superclass?(superclass, p)\n      if cv = inherited_class_var?(p, var_name)' \
    $'      if cv = inherited_class_var?(p, var_name)' \
    -- check_deep_chain_unbounded || status=1
  MUTATIONS_RUN=$((MUTATIONS_RUN + 1))
  # No mutations for the inherited-table reuse in all_instance_vars/all_class_vars: dropping it
  # answers identically (the entries merge in the same order either way), so no output-based
  # proof can catch it; the reuse is a memo, and pipeline 4f4's diamond timing ratio proves its
  # scaling instead (a rebuilt table per path costs 2^k builds).
else
  echo "  NOT RUN: the deep class chain baseline did not hold"
  status=1
fi
echo "  $MUTATIONS_RUN mutation proofs run"
fi

echo
if [ "$status" -eq 0 ]; then
  echo "ALL SEMANTIC DECLARATION CHECKS PASSED"
else
  echo "SEMANTIC DECLARATION CHECKS FAILED"
fi
exit "$status"

#!/usr/bin/env bash
# Verify call-site magic defaults in emitted IR and in hosted/native executables.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
REPO_NATIVE="$(native_path "$REPO")"
WORK_NATIVE="$(native_path "$WORK")"
export IYI_PATH="$REPO_NATIVE/src"
IYI="$REPO/bin/iyi"

# `__FILE__` and `__DIR__` are spelled as hosted spells them: with `\` on a Windows host, which an IR string constant
# writes as `\5c`. An IR string constant ends with `\00`.
file_in_ir() {
  if [ "$HOST_ID" = windows-x86_64 ]; then
    printf '%s' "$1" | sed 's|[/\\]|\\5c|g'
  else
    printf '%s' "$1"
  fi
}
dir_in_ir() {
  printf '%s\\00' "$(file_in_ir "$1")"
}
"$IYI" build -o "$WORK_NATIVE/native$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi"

fixture="$REPO_NATIVE/bench/fixtures/bodies_magic_payload.iyi"
"$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/magic.ir" --pipeline typed --emit ir -O0
grep -F 'call iyicc i32 (i32) @"*magic_line<Int32>:Int32"(i32 17)' "$WORK/magic.ir"
grep -F 'call iyicc i32 (i32) @"*magic_end<Int32>:Int32"(i32 20)' "$WORK/magic.ir"
grep -F "$(file_in_ir "$fixture")" "$WORK/magic.ir"
grep -F "$(dir_in_ir "$REPO_NATIVE/bench/fixtures")" "$WORK/magic.ir"
grep -F 'call iyicc ptr (ptr) @"*magic_file<String>:String"' "$WORK/magic.ir"
grep -F 'call iyicc ptr (ptr) @"*magic_dir<String>:String"' "$WORK/magic.ir"

fixture="$REPO_NATIVE/bench/fixtures/bodies_magic_output.iyi"
"$IYI" build --prelude empty -o "$WORK_NATIVE/hosted$EXE" "$fixture"
"$WORK/hosted$EXE" > "$WORK/hosted.out"
printf '\016\021' > "$WORK/expected.out"
cmp "$WORK/expected.out" "$WORK/hosted.out"
if [ "$HOST_ID" = darwin-arm64 ]; then
  "$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/native-out" --pipeline typed
  "$WORK/native-out" > "$WORK/native.out"
  cmp "$WORK/hosted.out" "$WORK/native.out"
  echo 'magic call-site literals and executable output match'
else
  host_limited 'default values: native executable linking and execution require Darwin arm64; IR and hosted checks still run'
fi

# An inline macro's text knows the line it was written on (hosted VirtualFile#line_origins): `__LINE__` and the
# call-site defaults inside `{% if %}` and `{% for %}` name the fixture's own lines, not the expansion's.
fixture="$REPO_NATIVE/bench/fixtures/bodies_magic_inline.iyi"
"$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/inline.ir" --pipeline typed --emit ir -O0
for call in 'magic_line<Int32>:Int32"(i32 15)' 'magic_end<Int32>:Int32"(i32 17)' 'magic_line<Int32>:Int32"(i32 25)' 'magic_line<Int32>:Int32"(i32 28)' 'putchar(i32 26)' 'putchar(i32 32)'; do
  grep -F "$call" "$WORK/inline.ir" > /dev/null || { echo "inline macro magic: no call with $call in the IR"; exit 1; }
done
if [ "$(grep -cF 'magic_line<Int32>:Int32"(i32 20)' "$WORK/inline.ir")" != 2 ]; then
  echo 'inline macro magic: the {% for %} body is not written at line 20 twice'
  exit 1
fi
"$IYI" build --prelude empty -o "$WORK_NATIVE/inline.hosted$EXE" "$fixture"
"$WORK/inline.hosted$EXE" > "$WORK/inline.hosted.out"
printf '\017\021\024\024\031\032\034\040' > "$WORK/inline.expected"
cmp "$WORK/inline.expected" "$WORK/inline.hosted.out"
echo 'inline macro magic lines match hosted'

# The origin lines of a big expansion are found by binary search: 20000 methods written by one top-level {% for %}
# types for a few times the work of a one-line program; with a scan of every line per mark (LocMark.lines_started_by) it
# took 22-32 s where that takes one.
big="$WORK/inline_big.iyi"
{
  echo '{% for i in (1..20000) %}'
  echo '  def m{{ i }}'
  echo '    {{ i }}'
  echo '  end'
  echo '{% end %}'
  echo 'puts m20000'
} > "$big"
. "$REPO/bench/lib/work_bound.sh"
echo 'puts 1' > "$WORK/inline_line.iyi"
big_options=(-o "$WORK_NATIVE/inline_big.ir" --pipeline typed --prelude --emit ir -O0)
line_cost="$(work_cost 2 "$WORK/native$EXE" "$WORK_NATIVE/inline_line.iyi" "${big_options[@]}")"
if ! work_bounded 8 "$line_cost" "$WORK/inline_big" "$WORK/native$EXE" "$(native_path "$big")" "${big_options[@]}" ||
   [ "$(cat "$WORK/inline_big.status")" != 0 ]; then
  echo "inline macro magic: a 20000-site {% for %} did not type for 8 times the work of a one-line program ($WORK_TIMES times)"
  tail -5 "$WORK/inline_big.err"
  exit 1
fi
echo "  20000-site inline expansion typed for $WORK_TIMES times the work of a one-line program"

# A subclass written under an instance of a generic class (`< Box(String)`) redeclares the variable the generic holds
# only with its type there: hosted refuses `@value : Int32?` under Box(String) and accepts it under Box(Int32). Only the
# typed pipeline has the instance, so this is its check.
fixture="$REPO_NATIVE/bench/fixtures/sem_err_ivar_redeclared_generic_superclass.iyi"
if "$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/generic_super.ir" --pipeline typed --prelude --emit ir -O0 > "$WORK/generic_super.log" 2>&1 ||
   ! grep -F "instance variable '@value' of Box(String), with Texts < Box(String), is already declared as (String | Nil) (trying to re-declare it in Texts as (Int32 | Nil))" "$WORK/generic_super.log" > /dev/null; then
  echo 'a redeclaration under a generic superclass instance is not refused as hosted refuses it:'
  cat "$WORK/generic_super.log"
  exit 1
fi
fixture="$REPO_NATIVE/bench/fixtures/ivarinit_valid_ancestors.iyi"
if ! "$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/valid_ancestors.ir" --pipeline typed --prelude --emit ir -O0 > "$WORK/valid_ancestors.log" 2>&1; then
  echo 'ivarinit_valid_ancestors.iyi (hosted accepts it) is refused by the typed pipeline:'
  tail -5 "$WORK/valid_ancestors.log"
  exit 1
fi
echo 'generic superclass redeclarations: refused and accepted as hosted'

caller="$REPO/bench/fixtures/bodies_magic_cross.iyi"
helper="$REPO/bench/fixtures/magic_site/helper.iyi"
expect_line() {
  got="$(sed -n "${2}p" "$1")"
  if [ "$got" != "$3" ]; then
    echo "fixture line $2 of $1 is '$got', expected '$3'"
    exit 1
  fi
}
expect_line "$caller" 19 'LibC.putchar(caller_line)'
expect_line "$caller" 20 'LibC.putchar(caller_line)'
expect_line "$caller" 21 'LibC.putchar(caller_line(40))'
expect_line "$caller" 24 'LibC.putchar(caller_end('
expect_line "$caller" 25 '))'
expect_line "$caller" 26 'outer'
expect_line "$caller" 27 'wrapped'
expect_line "$caller" 28 'named_magic(a: 11)'
expect_line "$caller" 29 'named_magic(c: 33, a: 12)'
expect_line "$caller" 30 'named_magic(b: "kept")'
expect_line "$helper" 12 '  nested('
expect_line "$helper" 13 '  )'
caller_dir="$(dirname "$caller")"
caller_native="$(native_path "$caller")"
caller_dir_native="$(native_path "$caller_dir")"
printf '\x13\x14\x28\x19\x0c\x0d\x07\x1b\x0b\x1c\x0c\x21\x1e\x1e' > "$WORK/cross.expected"
"$IYI" build --prelude empty -o "$WORK_NATIVE/cross.hosted$EXE" "$caller_native"
"$WORK/native$EXE" "$caller_native" -o "$WORK_NATIVE/cross.ir" --pipeline typed --emit ir -O0
grep -F "$(file_in_ir "$caller_native")" "$WORK/cross.ir"
grep -F "$(dir_in_ir "$caller_dir_native")" "$WORK/cross.ir"
# Hosted names a required file by its expanded path: `require "./magic_site/helper"` gives
# .../fixtures/magic_site/helper.iyi for __FILE__, with no `./` left in it.
helper_file="$caller_dir_native/magic_site/helper.iyi"
helper_dir_magic="$caller_dir_native/magic_site"
grep -F "$(file_in_ir "$helper_file")" "$WORK/cross.ir"
grep -F "$(dir_in_ir "$helper_dir_magic")" "$WORK/cross.ir"
grep -F 'kept' "$WORK/cross.ir"
if [ "$HOST_ID" = darwin-arm64 ]; then
  "$WORK/native$EXE" "$caller_native" -o "$WORK_NATIVE/cross.native" --pipeline typed
fi
fixture="$REPO_NATIVE/bench/fixtures/bodies_magic_splat.iyi"
"$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/splat" --pipeline typed > "$WORK/splat.log" 2>&1 || true
if grep -F 'a call with default arguments or a splat' "$WORK/splat.log"; then
  echo 'primitive splat still reached lowering as a splat:'
  cat "$WORK/splat.log"
  exit 1
fi
if ! grep -F 'a primitive call has no receiver' "$WORK/splat.log"; then
  echo 'primitive splat did not reach the receiver check:'
  cat "$WORK/splat.log"
  exit 1
fi
echo 'primitive splat is arity-specific; the next refusal is the missing receiver'

"$WORK/cross.hosted$EXE" > "$WORK/cross.hosted.out"
if ! cmp "$WORK/cross.expected" "$WORK/cross.hosted.out"; then
  echo 'hosted cross-file magic output differs from the call-site coordinates'
  echo 'expected:'
  od -An -tx1 "$WORK/cross.expected"
  echo 'hosted:'
  od -An -tx1 "$WORK/cross.hosted.out"
  exit 1
fi
if [ "$HOST_ID" = darwin-arm64 ]; then
  "$WORK/cross.native" > "$WORK/cross.native.out"
  if ! cmp "$WORK/cross.hosted.out" "$WORK/cross.native.out"; then
    echo 'native cross-file magic output differs from hosted'
    echo 'native:'
    od -An -x1 "$WORK/cross.native.out"
    exit 1
  fi
  echo 'cross-file magic coordinates, wrappers, and named omission match'
fi

# Arms of one union dispatch that default differently each take the values of their own def's magic defaults, as
# hosted's prepare_call_args appends them per target def: the call written at line 43 and closed at line 44 answers 43
# to the `__LINE__` arm, 44 to the `__END_LINE__` arm, and a String (60 here) to the `__FILE__` and `__DIR__` arms.
fixture="$REPO_NATIVE/bench/fixtures/bodies_union_magic_arms.iyi"
"$IYI" build --prelude empty -o "$WORK_NATIVE/union.hosted$EXE" "$fixture"
"$WORK/union.hosted$EXE" > "$WORK/union.hosted.out"
printf '+,<<' > "$WORK/union.expected"
cmp "$WORK/union.expected" "$WORK/union.hosted.out"
"$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/union.ir" --pipeline typed --emit ir -O0
grep -F 'i32 43' "$WORK/union.ir" > /dev/null || { echo 'union magic arms: no __LINE__ value 43 in the IR'; exit 1; }
grep -F 'i32 44' "$WORK/union.ir" > /dev/null || { echo 'union magic arms: no __END_LINE__ value 44 in the IR'; exit 1; }
grep -F "$(file_in_ir "$fixture")" "$WORK/union.ir" > /dev/null || { echo 'union magic arms: no __FILE__ value in the IR'; exit 1; }
grep -F "$(dir_in_ir "$REPO_NATIVE/bench/fixtures")" "$WORK/union.ir" > /dev/null || { echo 'union magic arms: no __DIR__ value in the IR'; exit 1; }
if [ "$HOST_ID" = darwin-arm64 ]; then
  "$WORK/native$EXE" "$fixture" -o "$WORK_NATIVE/union.native" --pipeline typed
  "$WORK/union.native" > "$WORK/union.native.out"
  cmp "$WORK/union.hosted.out" "$WORK/union.native.out"
fi
echo 'union dispatch arms take their own magic defaults'

# File names. Hosted names each file it parses: a file the command line or a `require` names is File.expand_path's
# (absolute on every host, `\` throughout on a Windows host, however the command line spelled it, a relative entry joined
# to the working directory), and a file an `import` finds is the root as written joined to the module path, in the host's
# separator (a relative IYI_PATH root, `./lib` or `lib/`, keeps its spelling; a second import of a file named another way
# names nothing new). `__FILE__`, `__DIR__`, a default argument, a macro's `filename`, a failed cast's place and the files a
# program requires or imports all read those names. A `#<loc:"file",line,column>` pragma, in macro text or in a file, names
# its file as written, and `#<loc:push>` and `#<loc:pop>` save and restore the place. Every name hosted prints for a fixture
# (its RUN output) is a string constant of the port's IR, and no other constant names a fixture file.
. "$REPO/bench/lib/mutation.sh"
names_dir="$REPO_NATIVE/bench/fixtures"
names_main="$names_dir/magic_names/main.iyi"
names_sep=:
[ "$HOST_OS" = windows ] && names_sep=';'
names_path="$REPO_NATIVE/src${names_sep}$names_dir/magic_names/lib"
names_tool="$WORK/native$EXE"

# names_const LINE: the IR string constant of a name hosted printed. A name written as is (a pragma's, a relative root's)
# keeps its `/`; only a `\` is written `\5c`.
names_const() {
  case "$1" in
    magic_names*|./magic_names*) printf '%s' "$1" | sed 's|\\|\\5c|g' ;;
    *) file_in_ir "$1" ;;
  esac
}

# names_case LABEL IYI_PATH ENTRY: the program runs from bench/fixtures.
names_case() {
  local label="$1" ipath="$2" entry="$3" hosted="$WORK/names.$1.hosted" line
  if [ ! -s "$hosted" ]; then
    if ! (cd "$names_dir" && IYI_PATH="$ipath" "$IYI" run "$entry") > "$hosted" 2> "$WORK/names.$label.err"; then
      echo "file names ($label): hosted cannot run $entry:"
      cat "$WORK/names.$label.err"
      exit 1
    fi
  fi
  if ! (cd "$names_dir" && IYI_PATH="$ipath" "$names_tool" "$entry" -o "$WORK_NATIVE/names.$label.ir" --pipeline typed --prelude --emit ir -O0) > "$WORK/names.$label.log" 2>&1; then
    echo "file names ($label): the port cannot build $entry:"
    tail -5 "$WORK/names.$label.log"
    return 2
  fi
  : > "$WORK/names.$label.want"
  while IFS= read -r line; do
    printf 'c"%s\\00"\n' "$(names_const "${line%$'\r'}")" >> "$WORK/names.$label.want"
  done < "$hosted"
  sort -u "$WORK/names.$label.want" -o "$WORK/names.$label.want"
  grep -a -o 'c"[^"]*magic_names[^"]*"' "$WORK/names.$label.ir" | sort -u > "$WORK/names.$label.got" || true
  if ! cmp -s "$WORK/names.$label.want" "$WORK/names.$label.got"; then
    echo "file names ($label): the names of $entry in the IR are not the names hosted prints"
    echo "  hosted prints:"
    sed 's/^/    /' "$WORK/names.$label.want"
    echo "  the IR holds:"
    sed 's/^/    /' "$WORK/names.$label.got"
    return 1
  fi
  return 0
}

# names_case_or_refused LABEL IYI_PATH ENTRY: names_case, where a mutant tool that cannot build the program is as decisive as
# one that names it wrongly.
names_case_or_refused() {
  local r=0
  names_case "$@" || r=$?
  [ "$r" = 2 ] && r=1
  return "$r"
}

# names_refusal LABEL IYI_PATH ENTRY: the site a macro's refusal names (a macro in an imported file reads outside its
# package), where both compilers refuse magic_names/refused.iyi.
names_refusal() {
  local label="$1" ipath="$2" entry="$3" want got
  want="$(cd "$names_dir" && IYI_PATH="$ipath" "$IYI" build -o "$WORK_NATIVE/refused.$label$EXE" "$entry" 2>&1 | grep -E -o '`read_file` at [^ ]*( \(reported at [^)]*\))?' | head -n 1 | tr -d '\r')"
  got="$(cd "$names_dir" && IYI_PATH="$ipath" "$names_tool" "$entry" -o "$WORK_NATIVE/refused.$label.ir" --pipeline typed --prelude --emit ir -O0 2>&1 | grep -E -o '`read_file` at [^ ]*( \(reported at [^)]*\))?' | head -n 1 | tr -d '\r')"
  if [ -z "$want" ] || [ "$want" != "$got" ]; then
    echo "file names ($label): the refusal of $entry names '$got', hosted names '$want'"
    return 1
  fi
  return 0
}

# names_refused LABEL ENTRY: both compilers refuse ENTRY and build nothing.
names_refused() {
  local label="$1" entry="$2" hs=0 ps=0
  rm -f "$WORK/refused.hosted.$label$EXE" "$WORK/refused.port.$label$EXE"
  (cd "$names_dir" && IYI_PATH="$names_path" "$IYI" build -o "$WORK_NATIVE/refused.hosted.$label$EXE" "$entry") > "$WORK/names.$label.hosted.log" 2>&1 || hs=$?
  (cd "$names_dir" && IYI_PATH="$names_path" "$names_tool" "$entry" -o "$WORK_NATIVE/refused.port.$label$EXE" --pipeline typed --prelude) > "$WORK/names.$label.log" 2>&1 || ps=$?
  if [ "$hs" = 0 ] || [ -e "$WORK/refused.hosted.$label$EXE" ]; then
    echo "file names ($label): hosted builds $entry"
    exit 1
  fi
  if [ "$ps" = 0 ] || [ -e "$WORK/refused.port.$label$EXE" ]; then
    echo "file names ($label): the port builds $entry, which hosted refuses:"
    grep -a "Error" "$WORK/names.$label.hosted.log" | head -n 2
    return 1
  fi
  return 0
}

# names_place LABEL ENTRY: the place a failed cast of ENTRY names, hosted's (its panic says `at file:line:column:line`: the
# expanded place, then the node's own line) is a string constant of the port's IR.
names_place() {
  local label="$1" entry="$2" place cache
  cache="$WORK/names.place.$(printf '%s' "$entry" | cksum | cut -d' ' -f1)"
  if [ ! -s "$cache" ]; then
    if ! (cd "$names_dir" && IYI_PATH="$names_path" "$IYI" build -o "$WORK_NATIVE/place.hosted$EXE" "$entry") > "$WORK/names.$label.log" 2>&1; then
      echo "file names ($label): hosted cannot build $entry:"
      tail -5 "$WORK/names.$label.log"
      exit 1
    fi
    (cd "$names_dir" && "$WORK/place.hosted$EXE") 2>&1 | tr -d '\r' | sed -n 's/.*failed, at \(.*\)$/\1/p' | head -n 1 > "$cache" || true
  fi
  place="$(cat "$cache")"
  if [ -z "$place" ]; then
    echo "file names ($label): the hosted program $entry names no place for its failed cast"
    exit 1
  fi
  if ! (cd "$names_dir" && IYI_PATH="$names_path" "$names_tool" "$entry" -o "$WORK_NATIVE/names.$label.ir" --pipeline typed --prelude --emit ir -O0) > "$WORK/names.$label.log" 2>&1; then
    echo "file names ($label): the port cannot build $entry:"
    tail -5 "$WORK/names.$label.log"
    return 2
  fi
  if ! grep -a -F -q "c\"$(names_const "$place")\\00\"" "$WORK/names.$label.ir"; then
    echo "file names ($label): the IR of $entry holds no constant for the place hosted names, $place:"
    grep -a -o 'c"[^"]*magic_names[^"]*:[0-9]*:[0-9]*"' "$WORK/names.$label.ir" | sort -u | sed 's/^/    /'
    return 1
  fi
  return 0
}

# names_lines LABEL ENTRY: the line each call of `at(line = __LINE__)` in ENTRY gets, the lines hosted prints, in the port's IR
# in order.
names_lines() {
  local label="$1" entry="$2" hosted="$WORK/names.$1.hosted"
  if [ ! -s "$hosted" ]; then
    if ! (cd "$names_dir" && IYI_PATH="$names_path" "$IYI" run "$entry") > "$hosted" 2> "$WORK/names.$label.err"; then
      echo "file names ($label): hosted cannot run $entry:"
      cat "$WORK/names.$label.err"
      exit 1
    fi
  fi
  tr -d '\r' < "$hosted" > "$WORK/names.$label.want"
  if ! grep -q -x 101 "$WORK/names.$label.want"; then
    echo "file names ($label): hosted does not move a line to a pragma's line:"
    cat "$WORK/names.$label.want"
    exit 1
  fi
  if ! (cd "$names_dir" && IYI_PATH="$names_path" "$names_tool" "$entry" -o "$WORK_NATIVE/names.$label.ir" --pipeline typed --prelude --emit ir -O0) > "$WORK/names.$label.log" 2>&1; then
    echo "file names ($label): the port cannot build $entry:"
    tail -5 "$WORK/names.$label.log"
    return 2
  fi
  grep -a 'call iyicc void (i32) @"\*at<Int32>:Nil"(i32 ' "$WORK/names.$label.ir" | sed 's/.*(i32 \([0-9]*\))$/\1/' > "$WORK/names.$label.got"
  if ! cmp -s "$WORK/names.$label.want" "$WORK/names.$label.got"; then
    echo "file names ($label): the lines the port gives the calls in $entry are not the lines hosted prints"
    echo "  hosted prints:"
    sed 's/^/    /' "$WORK/names.$label.want"
    echo "  the IR calls with:"
    sed 's/^/    /' "$WORK/names.$label.got"
    return 1
  fi
  return 0
}

names_native_main="$names_main"
[ "$HOST_OS" = windows ] && names_native_main="$(cygpath -w "$names_main")"
names_case absolute "$names_path" "$names_main"
if [ "$(head -n 1 "$WORK/names.absolute.hosted" | tr -d '\r')" != "$names_native_main" ]; then
  echo "file names: hosted names the entry '$(head -n 1 "$WORK/names.absolute.hosted")', not its expanded path '$names_native_main'"
  exit 1
fi
names_refusal absolute "$names_path" "$names_dir/magic_names/refused.iyi"
if [ "$HOST_OS" = windows ]; then
  names_case backslash "$names_path" "$(cygpath -w "$names_main")"
  names_case relative_backslash "$names_path" 'magic_names\main.iyi'
  names_case dot_backslash "$names_path" '.\magic_names\main.iyi'
  names_case dot_backslash_root "$REPO_NATIVE/src;.\\magic_names\\lib" 'magic_names/main.iyi'
  # The entry's last component has the case the file system holds.
  names_case case_entry "$names_path" 'magic_names/MAIN.iyi'
  if ! grep -F 'magic_names\main.iyi' "$WORK/names.case_entry.hosted" > /dev/null; then
    echo "file names: hosted does not name the entry with the case the file system holds"
    exit 1
  fi
else
  # `.//` is `./` and a slash more; a separator written twice is one.
  names_case slash_root "$REPO_NATIVE/src${names_sep}.//magic_names/lib" 'magic_names/main.iyi'
  names_case double_slash "$names_path" 'magic_names//main.iyi'
fi
names_case relative "$names_path" 'magic_names/main.iyi'
names_case dot_slash "$names_path" './magic_names/main.iyi'
names_case dotdot "$names_path" 'magic_names/../magic_names/main.iyi'
names_case updir "$names_path" '../fixtures/magic_names/main.iyi'
# A search root written relative is kept as written: hosted names the imported file `magic_names/lib/where/names.iyi`, with `./`
# and `..` as written.
names_case dot_root "$REPO_NATIVE/src${names_sep}./magic_names/lib" 'magic_names/main.iyi'
names_dot_want='./magic_names/lib/where/names.iyi'
[ "$HOST_OS" = windows ] && names_dot_want='.\magic_names\lib\where\names.iyi'
if ! grep -F "$names_dot_want" "$WORK/names.dot_root.hosted" > /dev/null; then
  echo "file names: hosted does not keep a search root written ./magic_names/lib as written"
  exit 1
fi
names_case relative_root "$REPO_NATIVE/src${names_sep}magic_names/lib" 'magic_names/main.iyi'
# A second import found under one relative root is named as the first (hosted takes the header root from the entry's header
# alone); a file both required by a relative path and imported through an absolute root is one file.
names_case dot_dir_root "$REPO_NATIVE/src${names_sep}magic_names/../magic_names/lib/" 'magic_names/main.iyi'
names_case double_root "$REPO_NATIVE/src${names_sep}magic_names/lib//" 'magic_names/main.iyi'
names_inner_want='magic_names/../magic_names/lib/where/inner.iyi'
[ "$HOST_OS" = windows ] && names_inner_want='magic_names\..\magic_names\lib\where\inner.iyi'
if ! grep -F "$names_inner_want" "$WORK/names.dot_dir_root.hosted" > /dev/null; then
  echo "file names: hosted does not name an imported file '$names_inner_want'"
  exit 1
fi
names_case dup "$names_path" './magic_names/dup/main.iyi'
# A file found beside the entry (the entry's directory is a search root) is named absolutely, a relative entry or not.
names_case entrydir "$names_path" 'magic_names/entrydir_main.iyi'
names_case entrydir_dot "$names_path" './magic_names/entrydir_main.iyi'
# An entry with a `module` header finds what lies beside it before the header's root.
names_case entrydir_header "$names_path" 'magic_names/entrydir_header.iyi'
# The ported command driver builds its search path with an origin (command/execute.iyi), not as compile_native does: the
# program it runs prints what hosted prints for a root written `./lib`.
names_stage1_check() {
  local stage1="$WORK_NATIVE/names-stage1$EXE"
  rm -f "$stage1"
  if ! "$IYI" build -o "$stage1" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/names.stage1.build" 2>&1; then
    echo "stage one did not build:"
    tail -5 "$WORK/names.stage1.build"
    return 2
  fi
  if ! (cd "$names_dir" && IYI_PATH="$REPO_NATIVE/src${names_sep}./magic_names/lib" "$stage1" run magic_names/main.iyi) > "$WORK/names.stage1.out" 2> "$WORK/names.stage1.err"; then
    echo "stage one cannot run the fixture:"
    tail -5 "$WORK/names.stage1.err"
    return 2
  fi
  if ! cmp -s <(tr -d '\r' < "$WORK/names.stage1.out") <(tr -d '\r' < "$WORK/names.dot_root.hosted"); then
    echo "file names (stage one): the program prints other names than hosted does for a root written ./lib:"
    diff <(tr -d '\r' < "$WORK/names.dot_root.hosted") <(tr -d '\r' < "$WORK/names.stage1.out") | head -10
    return 1
  fi
  return 0
}
names_stage1_check || exit 1
names_refusal relative_root "$REPO_NATIVE/src${names_sep}magic_names/lib" 'magic_names/refused.iyi'
names_refusal pragma "$names_path" 'magic_names/refused_pragma.iyi'
names_refusal pragma_absolute "$names_path" "$names_dir/magic_names/refused_pragma.iyi"
names_refusal spoof "$names_path" 'magic_names/refused_spoof.iyi'
# One file by two spellings is named as the first import named it, and a module in a header root as the header root.
names_case twice "$names_path" 'magic_names/twice.iyi'
names_case twice_absolute "$names_path" "$names_dir/magic_names/twice.iyi"
names_case reached "$REPO_NATIVE/src${names_sep}magic_names/../magic_names/lib" 'magic_names/reached.iyi'
names_case header "$names_path" 'magic_names/hdr.iyi'
names_case header_absolute "$names_path" "$names_dir/magic_names/hdr.iyi"
# A pragma's file is as written: the file's own spelling too, relative or absolute.
names_case pragma_absolute "$names_path" "$names_dir/magic_names/pragma.iyi"
names_case pragma_relative "$names_path" 'magic_names/pragma.iyi'
names_case pragma_dot "$names_path" './magic_names/pragma.iyi'
names_case pragma_site "$names_path" 'magic_names/pragma_site.iyi'
names_case pragma_require "$names_path" 'magic_names/pragma_require.iyi'
names_case pragma_import "$names_path" 'magic_names/pragma_import.iyi'
names_place place_empty 'magic_names/pragma_cast_empty.iyi'
names_lines pragma_lines 'magic_names/pragma_lines.iyi'
names_refused pragma_bad 'magic_names/pragma_bad.iyi'
names_place place_absolute "$names_dir/magic_names/casts.iyi"
names_place place_relative 'magic_names/casts.iyi'
names_place place_pragma 'magic_names/pragma_cast.iyi'
names_place place_site 'magic_names/cast_site.iyi'
echo 'file names: __FILE__, __DIR__, defaults, casts, required and imported files, pragmas are named as hosted names them'

# The mutants change code every host runs.
names_mutant_check() {
  local mutant="$WORK_NATIVE/names-mutant$EXE" label
  rm -f "$mutant" "$WORK"/names.mutant_*
  if ! "$IYI" build -o "$mutant" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/names.mutant.build" 2>&1; then
    echo "names mutant did not build:"
    tail -5 "$WORK/names.mutant.build"
    return 2
  fi
  names_tool="$mutant"
  # The hosted answers are the ones already taken, kept under each mutant label's name.
  for label in relative dot_root relative_root dot_dir_root dup entrydir entrydir_header twice reached header pragma_relative pragma_site pragma_require pragma_import pragma_lines; do
    cp "$WORK/names.$label.hosted" "$WORK/names.mutant_$label.hosted"
  done
  local rc=0
  if [ "$HOST_OS" = windows ]; then
    cp "$WORK/names.case_entry.hosted" "$WORK/names.mutant_case_entry.hosted"
    names_case mutant_case_entry "$names_path" 'magic_names/MAIN.iyi' > "$WORK/names.mutant.out" || rc=$?
    [ "$rc" = 2 ] && tail -n 12 "$WORK/names.mutant.out"
    [ "$rc" = 0 ] || { names_tool="$WORK/native$EXE"; return "$rc"; }
  fi
  names_case mutant_relative "$names_path" 'magic_names/main.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_dot_root "$REPO_NATIVE/src${names_sep}./magic_names/lib" 'magic_names/main.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_relative_root "$REPO_NATIVE/src${names_sep}magic_names/lib" 'magic_names/main.iyi' >> "$WORK/names.mutant.out" &&
    names_refusal mutant_relative_root "$REPO_NATIVE/src${names_sep}magic_names/lib" 'magic_names/refused.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_dot_dir_root "$REPO_NATIVE/src${names_sep}magic_names/../magic_names/lib/" 'magic_names/main.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_dup "$names_path" './magic_names/dup/main.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_entrydir "$names_path" 'magic_names/entrydir_main.iyi' >> "$WORK/names.mutant.out" &&
    names_case_or_refused mutant_entrydir_header "$names_path" 'magic_names/entrydir_header.iyi' >> "$WORK/names.mutant.out" &&
    names_refusal mutant_pragma "$names_path" 'magic_names/refused_pragma.iyi' >> "$WORK/names.mutant.out" &&
    names_refusal mutant_spoof "$names_path" 'magic_names/refused_spoof.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_twice "$names_path" 'magic_names/twice.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_reached "$REPO_NATIVE/src${names_sep}magic_names/../magic_names/lib" 'magic_names/reached.iyi' >> "$WORK/names.mutant.out" &&
    names_case_or_refused mutant_header "$names_path" 'magic_names/hdr.iyi' >> "$WORK/names.mutant.out" &&
    names_case mutant_pragma_relative "$names_path" 'magic_names/pragma.iyi' >> "$WORK/names.mutant.out" &&
    names_case_or_refused mutant_pragma_site "$names_path" 'magic_names/pragma_site.iyi' >> "$WORK/names.mutant.out" &&
    names_case_or_refused mutant_pragma_require "$names_path" 'magic_names/pragma_require.iyi' >> "$WORK/names.mutant.out" &&
    names_case_or_refused mutant_pragma_import "$names_path" 'magic_names/pragma_import.iyi' >> "$WORK/names.mutant.out" &&
    names_place mutant_place_empty 'magic_names/pragma_cast_empty.iyi' >> "$WORK/names.mutant.out" &&
    names_lines mutant_pragma_lines 'magic_names/pragma_lines.iyi' >> "$WORK/names.mutant.out" &&
    names_refused mutant_pragma_bad 'magic_names/pragma_bad.iyi' >> "$WORK/names.mutant.out" &&
    names_place mutant_place_relative 'magic_names/casts.iyi' >> "$WORK/names.mutant.out" &&
    names_place mutant_place_pragma 'magic_names/pragma_cast.iyi' >> "$WORK/names.mutant.out" &&
    names_place mutant_place_site 'magic_names/cast_site.iyi' >> "$WORK/names.mutant.out" || rc=$?
  names_tool="$WORK/native$EXE"
  # A tool that built every program but one of these is no answer about names: say which, and what it printed.
  [ "$rc" = 2 ] && tail -n 12 "$WORK/names.mutant.out"
  return "$rc"
}
names_status=0
prove_mutation "a required file or the entry keeps the name it was written under" "$REPO/src/compiler/loader.iyi" \
  '      HostNames.record(clean_fn, File.expand_path(clean_fn, @working_dir || hosted_current_dir))' \
  '      HostNames.record(clean_fn, clean_fn)' \
  -- names_mutant_check || names_status=1
prove_mutation "an imported file keeps the front end's spelling of its root" "$REPO/src/compiler/loader.iyi" \
  'HostNames.record(clean_fn, HostNames.native(import_name))' \
  'HostNames.record(clean_fn, clean_fn)' \
  -- names_mutant_check || names_status=1
prove_mutation "a search root loses the spelling it was written with" "$REPO/src/compiler/loader.iyi" \
  'roots << {entry, @written_entries[index]}' \
  'roots << {entry, entry}' \
  -- names_mutant_check || names_status=1
# (A second spelling of a file loaded once is one file to three layers of the loader (spelling, the import resolution's
# first name, HostNames' path key): taking any one away leaves the names as hosted's, so no proof of the HostNames path
# key alone can be decisive: dropped with t17-iyipath-panic's import resolution.)
prove_mutation "an imported file's name takes the header root of the first module with a header" "$REPO/src/compiler/loader.iyi" \
  '    # The name hosted gives the file (HostNames): the first load names it' \
  '    @header_root = IyiPath.header_root_of(clean_fn, source, @working_dir) if @header_root.nil?
    # The name hosted gives the file (HostNames): the first load names it' \
  -- names_mutant_check || names_status=1
prove_mutation "the command driver's search roots are named by their cleaned text" "$REPO/src/compiler/loader.iyi" \
  '          written << normalized' \
  '          written << cleaned' \
  -- names_stage1_check || names_status=1
# (Both asks of the made-absolute path change: on a Mac the second, the volume's answer for another spelling of the same
# file, finds the root the first one lost, so changing the first alone is caught on Linux and Windows and not on darwin.)
prove_mutation "a relative entry with a module header is rooted nowhere" "$REPO/src/compiler/loader.iyi" \
  '      unless IyiPath.header_suffix?(expanded, suffix)
        return nil unless IyiPath.header_spelling_same_file?(expanded, suffix)' \
  '      unless IyiPath.header_suffix?(expanded, suffix + "x")
        return nil unless IyiPath.header_spelling_same_file?(expanded, suffix + "x")' \
  -- names_mutant_check || names_status=1
prove_mutation "a statement's __FILE__ reads the name the parser was given" "$REPO/src/compiler/syntax/parser.iyi" \
  'file = @host_paths && !loc.pragma_file ? HostNames.of(loc.filename) : loc.filename' \
  'file = loc.filename' \
  -- names_mutant_check || names_status=1
prove_mutation "a statement's __FILE__ names a pragma's file as hosted names a file" "$REPO/src/compiler/syntax/parser.iyi" \
  'file = @host_paths && !loc.pragma_file ? HostNames.of(loc.filename) : loc.filename' \
  'file = @host_paths ? HostNames.of(loc.filename) : loc.filename' \
  -- names_mutant_check || names_status=1
prove_mutation "a statement's __DIR__ reads the name the parser was given" "$REPO/src/compiler/syntax/parser.iyi" \
  'dir = @host_paths && !loc.pragma_file ? MagicConstant.expand_host_dir(loc) : MagicConstant.expand_dir(loc)' \
  'dir = MagicConstant.expand_dir(loc)' \
  -- names_mutant_check || names_status=1
prove_mutation "a default argument's __FILE__ reads the front end's name" "$REPO/src/compiler/syntax/ast.iyi" \
  '    HostNames.of(location.filename)' \
  '    location.filename' \
  -- names_mutant_check || names_status=1
prove_mutation "a failed cast's place ends with the node's own line" "$REPO/src/compiler/lower/primitives.iyi" \
  '    place = "#{place}:#{loc.line_number}" if name.starts_with?("__iyi_")' \
  '    place = "#{place}"' \
  -- names_mutant_check || names_status=1
prove_mutation "a failed cast in a macro's text names the text's own column, not the site's" "$REPO/src/compiler/foundation/location.iyi" \
  '    macro_expansion && site_line > 0 ? site_column : @column_number' \
  '    @column_number' \
  -- names_mutant_check || names_status=1
prove_mutation "a default argument's __FILE__ names a pragma's file as hosted names a file" "$REPO/src/compiler/syntax/ast.iyi" \
  '    return location.filename if location.pragma_file' \
  '    location.filename' \
  -- names_mutant_check || names_status=1
prove_mutation "a default argument's __DIR__ reads the front end's name" "$REPO/src/compiler/syntax/ast.iyi" \
  '    if dir = HostNames.dir_of(location.filename)' \
  '    if dir = HostNames.dir_of("")' \
  -- names_mutant_check || names_status=1
prove_mutation "a macro's filename is the expanded name of a file an import found" "$REPO/src/compiler/macros/methods.iyi" \
  'StringLiteral.new(loc.pragma_file ? loc.filename : HostNames.expanded(loc.filename))' \
  'StringLiteral.new(loc.pragma_file ? loc.filename : File.expand_path(loc.filename))' \
  -- names_mutant_check || names_status=1
prove_mutation "a macro's filename names a pragma's file as hosted names a file" "$REPO/src/compiler/macros/methods.iyi" \
  'StringLiteral.new(loc.pragma_file ? loc.filename : HostNames.expanded(loc.filename))' \
  'StringLiteral.new(HostNames.expanded(loc.filename))' \
  -- names_mutant_check || names_status=1
prove_mutation "a macro's site is the expanded name of a file an import found" "$REPO/src/compiler/macros/interpreter.iyi" \
  'if named = HostNames.recorded(file)' \
  'if named = HostNames.recorded("")' \
  -- names_mutant_check || names_status=1
prove_mutation "a failed cast's place is the front end's name of the file" "$REPO/src/compiler/lower/helpers.iyi" \
  '  named = pragma_file ? filename : (HostNames.recorded(filename) || host_filename(filename, windows))' \
  '  named = pragma_file ? filename : host_filename(filename, windows)' \
  -- names_mutant_check || names_status=1
prove_mutation "a failed cast's place after a pragma is the file hosted names" "$REPO/src/compiler/lower/helpers.iyi" \
  '  named = pragma_file ? filename : (HostNames.recorded(filename) || host_filename(filename, windows))' \
  '  named = HostNames.recorded(filename) || host_filename(filename, windows)' \
  -- names_mutant_check || names_status=1
prove_mutation "a location pragma is a comment" "$REPO/src/compiler/syntax/lexer.iyi" \
  '    return false if @pos + 5 >= @source.bytesize' \
  '    return false' \
  -- names_mutant_check || names_status=1
prove_mutation "a pragma in a file moves the package that owns its macros" "$REPO/src/compiler/syntax/lexer.iyi" \
  '    @origin = @reads_expansion ? "" : @source_name' \
  '    @origin = ""' \
  -- names_mutant_check || names_status=1
prove_mutation "a location pragma of no form is a comment" "$REPO/src/compiler/syntax/lexer.iyi" \
  $'    else\n      raise_syntax_error("expected #<loc:push>, #<loc:pop> or #<loc:\\"...\\">")\n    end\n  end\n\n  # A pragma names a source file\'s place' \
  $'    else\n      nil\n    end\n  end\n\n  # A pragma names a source file\'s place' \
  -- names_mutant_check || names_status=1
# The loader's own resolution (Loader#resolutions) answers an import first, so the proof takes it away with the entry's directory.
prove_mutation "the entry's directory is not searched for an import before the header root" "$REPO/src/compiler/compiler.iyi" \
  '    prog.entry_dir = dir_of(entry.filename)
    prog.import_resolutions = loader.resolutions' \
  '    prog.entry_dir = nil
    prog.import_resolutions = SemanticProgram.new.import_resolutions' \
  -- names_mutant_check || names_status=1
prove_mutation "an inline site after a pragma is written in the file the pragma names" "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '    parser.pragma_named = written.pragma_file' \
  '    parser.pragma_named = false' \
  -- names_mutant_check || names_status=1
prove_mutation "a macro call after a pragma is written in the file the pragma names" "$REPO/src/compiler/macros/engine.iyi" \
  '    parser.pragma_named = written' \
  '    parser.pragma_named = false' \
  -- names_mutant_check || names_status=1
prove_mutation "a require after a pragma is read from the file read" "$REPO/src/compiler/loader.iyi" \
  'found = @iyi_path.find_all(mod_path, entry.base_dir || relative_dir, @header_root)' \
  'found = @iyi_path.find_all(mod_path, relative_dir, @header_root)' \
  -- names_mutant_check || names_status=1
prove_mutation "a file's imports are keyed by the name a pragma wrote" "$REPO/src/compiler/foundation/location.iyi" \
  '    file.pragma_file && !file.macro_origin.empty? ? file.macro_origin : file.filename' \
  '    file.filename' \
  -- names_mutant_check || names_status=1
prove_mutation "a pragma that names no file leaves a failed cast with no file" "$REPO/src/compiler/lower/helpers.iyi" \
  '  return "#{line}:#{column}" if filename.empty? && !pragma_file' \
  '  return "#{line}:#{column}" if filename.empty?' \
  -- names_mutant_check || names_status=1
prove_mutation "a pop does not go back to the line a push saved" "$REPO/src/compiler/syntax/lexer.iyi" \
  '    @line_number = @stacked_line_number
    @column_number = @stacked_column_number
    @macro_expansion = @stacked_macro_expansion
    @macro_site_line = @stacked_site_line
    @pragma_file = @stacked_pragma_file' \
  '    @column_number = @stacked_column_number
    @macro_expansion = @stacked_macro_expansion
    @macro_site_line = @stacked_site_line
    @pragma_file = @stacked_pragma_file' \
  -- names_mutant_check || names_status=1
prove_mutation "a pragma's file is a file hosted names" "$REPO/src/compiler/syntax/lexer.iyi" \
  '    @pragma_file = true
    sync_token_place' \
  '    @pragma_file = false
    sync_token_place' \
  -- names_mutant_check || names_status=1
[ "$names_status" = 0 ] || exit 1
if [ "$HOST_OS" = windows ]; then
  names_status=0
  prove_mutation "the entry is named with the case it was typed in" "$REPO/src/compiler/loader.iyi" \
    '      named = HostNames.disk_case(named)' \
    '      named = named.to_s' \
    -- names_mutant_check || names_status=1
  prove_mutation "an imported file keeps the front end's separators" "$REPO/src/compiler/loader.iyi" \
    'HostNames.record(clean_fn, HostNames.native(import_name))' \
    'HostNames.record(clean_fn, import_name)' \
    -- names_mutant_check || names_status=1
  [ "$names_status" = 0 ] || exit 1
fi

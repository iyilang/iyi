#!/usr/bin/env bash
# bash, as CI runs it and as every other gate here is written: the cases set
# variables in front of calls to this file's own functions, and a POSIX sh
# need not pass those to the commands a function runs (dash 0.5.10 does not).
set -eu

case $0 in */*) here=${0%/*} ;; *) here=. ;; esac
root=$(CDPATH= cd "$here/.." && pwd -P)
tool=${1:-$root/scripts/crystal-upstream.sh}
tool_shell=${2:-/bin/sh}
tool_option=${3:-}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/crystal-upstream-exercise.XXXXXX")
tmp=$(CDPATH= cd "$tmp" && pwd -P)
cleanup() {
  result=$?
  trap - 0
  if [ "$result" -ne 0 ] && [ ! -e "$tmp/failure-reported" ]; then
    printf 'FAIL %s %s: unexpected exit %s\n' "${number:-0}" "${name:-setup}" "$result"
  fi
  rm -rf "$tmp"
  [ "$result" -eq 0 ] || exit 1
}
trap cleanup 0
trap 'exit 1' 1 2 15
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT
unset IYI_CRYSTAL_UPSTREAM IYI_CRYSTAL_UPSTREAM_SOURCE IYI_CRYSTAL_UPSTREAM_CACHE IYI_CRYSTAL_UPSTREAM_EDITS
real_git=$(command -v git)
export real_git
source_repo=$tmp/source
number=0
fixture_number=0
status=0

scenario() { number=$((number + 1)); name=$1; }
pass() { printf 'PASS %s %s\n' "$number" "$name"; }
fail() {
  observed=$(awk '{ if (NR > 1) printf " | "; printf "%s", $0 }' "$tmp/out" "$tmp/err" 2>/dev/null || :)
  : > "$tmp/failure-reported"
  printf 'FAIL %s %s: %s (exit %s; %s)\n' "$number" "$name" "$1" "$status" "$observed"
  exit 1
}
# revert <current file> <output> <text a fix wrote> <text it replaced>: the current file with that
# one fix undone, for a control that must fail. The text has to be on exactly one line: a control
# that reverts nothing would pass for the wrong reason.
revert() {
  REVERT_FROM=$3 REVERT_TO=$4 awk '
    {
      at = index($0, ENVIRON["REVERT_FROM"])
      if (at) {
        $0 = substr($0, 1, at - 1) ENVIRON["REVERT_TO"] substr($0, at + length(ENVIRON["REVERT_FROM"]))
        found++
      }
      print
    }
    END { if (found != 1) exit 1 }
  ' "$1" > "$2" || fail "$1 does not hold the text a control reverts on exactly one line"
}
run() (
  cd "$repo"
  IYI_CRYSTAL_UPSTREAM_SOURCE=${IYI_CRYSTAL_UPSTREAM_SOURCE-$source_repo}
  export IYI_CRYSTAL_UPSTREAM_SOURCE
  if [ -n "$tool_option" ]; then
    "$tool_shell" "$tool_option" scripts/crystal-upstream.sh "$@"
  else
    "$tool_shell" scripts/crystal-upstream.sh "$@"
  fi
)
capture() {
  status=0
  run "$@" > "$tmp/out" 2> "$tmp/err" || status=$?
}
expect_ok() {
  capture "$@"
  [ "$status" -eq 0 ] || fail 'expected success'
  [ "$(awk 'NR == 1 { print } END { if (NR != 1) print "extra output" }' "$tmp/out")" = ok ] || fail 'expected only ok on stdout'
}
expect_error() {
  capture "$@"
  [ "$status" -eq 1 ] || fail 'expected exit 1'
  [ ! -s "$tmp/out" ] || fail 'expected empty stdout'
}
fixture() {
  fixture_number=$((fixture_number + 1))
  repo=$tmp/repo$fixture_number
  mkdir -p "$repo"
  git -c init.defaultBranch=main init -q "$repo"
  git -C "$repo" fetch -q "$source_repo" "$pin"
  git -C "$source_repo" archive "$pin" > "$tmp/fixture.tar"
  (cd "$repo" && tar -xf "$tmp/fixture.tar")
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
  mkdir -p "$repo/scripts"
  cp "$tool" "$repo/scripts/crystal-upstream.sh"
  printf '%s\n' 'fork version' > "$repo/src/changed.cr"
  git -C "$repo" add src/changed.cr
  printf '%s\n' 'local edit' > "$repo/src/dirty.cr"
}
ready() {
  fixture
  capture init "$pin"
  [ "$status" -eq 0 ] || fail 'fixture init failed'
  capture take --all
  [ "$status" -eq 0 ] || fail 'fixture take failed'
  git -C "$repo" add src/dirty.cr
  expect_ok check
  expect_ok ensure
}
check_problem() {
  expected=$1
  expect_error check
  grep -F -q "$expected" "$tmp/err" || fail "missing diagnostic: $expected"
}
copy_baseline() {
  cp "$repo/crystal-upstream.lock" "$tmp/baseline-lock"
  cp "$repo/.gitignore" "$tmp/baseline-ignore"
}
restore_baseline() {
  cp "$tmp/baseline-lock" "$repo/crystal-upstream.lock"
  cp "$tmp/baseline-ignore" "$repo/.gitignore"
}
sync_block() {
  printf '%s\n' 'notes' '# BEGIN crystal-upstream' > "$repo/.gitignore"
  awk -F '\t' '!/^#/ { print "/" $2 }' "$repo/crystal-upstream.lock" >> "$repo/.gitignore"
  printf '%s\n' '# END crystal-upstream' >> "$repo/.gitignore"
}
new_pin_lock() {
  new_a=$(git -C "$source_repo" ls-tree "$pin2" -- src/a.cr)
  new_b=$(git -C "$source_repo" ls-tree "$pin2" -- src/b.cr)
  awk -F '\t' -v pin="$pin2" -v a="$new_a" -v b="$new_b" '
    /^# commit / { print "# commit " pin; next }
    $2 == "src/a.cr" { print a; next }
    $2 == "src/b.cr" { print b; next }
    { print }
  ' "$repo/crystal-upstream.lock" > "$tmp/new-lock"
  cp "$tmp/new-lock" "$repo/crystal-upstream.lock"
  touch -t 200101010101 "$repo/crystal-upstream.lock"
}

mkdir -p "$source_repo/src/compiler" "$source_repo/spec" "$source_repo/doc"
git -c init.defaultBranch=main init -q "$source_repo"
printf '%s\n' 'alpha original' > "$source_repo/src/a.cr"
printf '%s\n' 'beta original' > "$source_repo/src/b.cr"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$source_repo/src/exec.sh"
chmod +x "$source_repo/src/exec.sh"
ln -s a.cr "$source_repo/src/link.cr"
printf '%s\n' 'upstream version' > "$source_repo/src/changed.cr"
printf '%s\n' 'upstream dirty file' > "$source_repo/src/dirty.cr"
printf '%s\n' 'compiler stays tracked' > "$source_repo/src/compiler/own.cr"
printf '%s\n' 'upstream spec' > "$source_repo/spec/z_spec.cr"
printf '%s\n' 'documentation stays tracked' > "$source_repo/doc/own.md"
printf '%s\n' 'notes' > "$source_repo/.gitignore"
git -C "$source_repo" add .
git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm initial
pin=$(git -C "$source_repo" rev-parse HEAD)
printf '%s\n' 'alpha upstream update' > "$source_repo/src/a.cr"
printf '%s\n' 'beta upstream update' > "$source_repo/src/b.cr"
git -C "$source_repo" add src/a.cr src/b.cr
git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm update
pin2=$(git -C "$source_repo" rev-parse HEAD)

# Set CRYSTAL_UPSTREAM_EXERCISE_CASE to one name below to run it alone.
# The first argument still selects the materializer under test.
selected=${CRYSTAL_UPSTREAM_EXERCISE_CASE:-}
run_case() {
  case_id=$1
  shift
  if [ -z "$selected" ] || [ "$selected" = "$case_id" ]; then
    scenario "$case_id"
    "$@"
    pass
    [ -z "$selected" ] || exit 0
  fi
}

remove_locked_path() {
  awk -F '\t' -v path="$1" '$2 != path { print }' "$repo/crystal-upstream.lock" > "$tmp/reduced-lock"
  cp "$tmp/reduced-lock" "$repo/crystal-upstream.lock"
  sync_block
}

no_wait() {
  mkdir -p "$tmp/no-wait"
  printf '#!/bin/sh\nexit 0\n' > "$tmp/no-wait/sleep"
  chmod +x "$tmp/no-wait/sleep"
}

publication_failure() {
  action=$1
  ready
  cp "$repo/crystal-upstream.lock" "$tmp/original-lock"
  new_pin_lock
  mkdir -p "$tmp/fail-publish"
  cat > "$tmp/fail-publish/cp" <<'FAIL_COPY'
#!/bin/sh
for last do :; done
if [ "$last" = "$FAIL_STATE_TARGET" ] && [ ! -e "$FAIL_STATE_MARKER" ]; then
  : > "$FAIL_STATE_MARKER"
  exit 73
fi
exec /bin/cp "$@"
FAIL_COPY
  cp "$tmp/fail-publish/cp" "$tmp/fail-publish/mv"
  sed_script='s@/bin/cp@/bin/mv@'
  sed "$sed_script" "$tmp/fail-publish/mv" > "$tmp/fail-publish/mv.new"
  mv "$tmp/fail-publish/mv.new" "$tmp/fail-publish/mv"
  chmod +x "$tmp/fail-publish/cp" "$tmp/fail-publish/mv"
  FAIL_STATE_TARGET=$repo/.build/crystal-upstream/lock
  FAIL_STATE_MARKER=$tmp/publish-failed-$fixture_number
  export FAIL_STATE_TARGET FAIL_STATE_MARKER
  if [ "$action" = restore ]; then
    PATH="$tmp/fail-publish:$PATH" capture restore src/a.cr
  else
    PATH="$tmp/fail-publish:$PATH" capture ensure
  fi
  [ -e "$FAIL_STATE_MARKER" ] || fail 'publication failure injection was not reached'
  [ "$status" -ne 0 ] || fail 'publication failure was reported as success'
  cp "$tmp/original-lock" "$repo/crystal-upstream.lock"
  before=$(git hash-object "$repo/src/a.cr")
  capture ensure
  if [ "$status" -eq 0 ]; then
    [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'old lock was accepted with the new file'
  else
    [ -s "$tmp/err" ] || fail 'recovery failed without a diagnostic'
    [ "$(git hash-object "$repo/src/a.cr")" = "$before" ] || fail 'failed recovery overwrote the file'
  fi
}

tracked_intersection() {
  mode=$1
  ready
  git -C "$repo" add -f src/a.cr
  case $mode in
    fast) expect_error ensure ;;
    keep) (IYI_CRYSTAL_UPSTREAM_EDITS=keep expect_error ensure) ;;
    restore) expect_error restore src/a.cr ;;
    changed) new_pin_lock; expect_error ensure ;;
  esac
  grep -Fq 'src/a.cr' "$tmp/err" || fail 'tracked path not identified'
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'tracked file was changed'
  [ "$(git -C "$repo" show :src/a.cr)" = 'alpha original' ] || fail 'tracked index was changed'
}

retired_path() {
  mode=$1
  ready
  case $mode in
    clean)
      remove_locked_path src/b.cr
      expect_ok ensure
      [ ! -e "$repo/src/b.cr" ] || fail 'clean retired file remains'
      ;;
    edited)
      printf '%s\n' 'retired edit' > "$repo/src/b.cr"
      remove_locked_path src/b.cr
      expect_error ensure
      grep -Fq 'src/b.cr' "$tmp/err" || fail 'edited retired path not identified'
      [ "$(cat "$repo/src/b.cr")" = 'retired edit' ] || fail 'retired edit was lost'
      ;;
    adopt)
      printf '%s\n' 'adopted edit' > "$repo/src/b.cr"
      capture adopt src/b.cr
      [ "$status" -eq 0 ] || fail 'adopt failed'
      expect_ok ensure
      [ "$(cat "$repo/src/b.cr")" = 'adopted edit' ] || fail 'adopted file was removed'
      ;;
    tracked)
      git -C "$repo" add -f src/b.cr
      remove_locked_path src/b.cr
      expect_ok ensure
      [ "$(cat "$repo/src/b.cr")" = 'beta original' ] || fail 'tracked retired file was removed'
      ;;
  esac
}

weak_git_settings() {
  ready
  git -C "$repo" config core.ignoreStat true
  git -C "$repo" config core.trustctime false
  git -C "$repo" config core.checkStat minimal
  rm -rf "$repo/.build/crystal-upstream"
  rm "$repo/src/a.cr"
  expect_ok ensure
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'missing file not restored under Git settings'
  rm "$repo/src/a.cr"
  expect_ok ensure
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'fast path missed a deleted file'
}

mutex_case() {
  mode=$1
  ready
  rm "$repo/.build/crystal-upstream/index" "$repo/src/a.cr"
  no_wait
  case $mode in
    dead)
      (exit 0) & dead=$!
      wait "$dead"
      mkdir "$repo/.build/crystal-upstream/mutex"
      printf '%s\n' "$dead" > "$repo/.build/crystal-upstream/mutex/pid"
      PATH="$tmp/no-wait:$PATH" expect_ok ensure
      [ -f "$repo/src/a.cr" ] || fail 'stale mutex prevented repair'
      ;;
    ownerless)
      mkdir "$repo/.build/crystal-upstream/mutex"
      touch -t 200101010101 "$repo/.build/crystal-upstream/mutex"
      expect_ok ensure
      [ -f "$repo/src/a.cr" ] || fail 'ownerless mutex prevented repair'
      ;;
    ownerless-live)
      mkdir "$repo/.build/crystal-upstream/mutex"
      (
        sleep 0.1
        printf '%s\n' "$$" > "$repo/.build/crystal-upstream/mutex/pid"
        sleep 0.3
        [ ! -e "$repo/src/a.cr" ] || : > "$tmp/owner-was-bypassed"
        rm -rf "$repo/.build/crystal-upstream/mutex"
      ) & writer=$!
      capture ensure
      wait "$writer" || fail 'owner could not publish its pid'
      [ "$status" -eq 0 ] || fail 'ensure failed after the live owner released its lock'
      [ ! -e "$tmp/owner-was-bypassed" ] || fail 'new live owner was bypassed'
      [ -f "$repo/src/a.cr" ] || fail 'released live owner did not allow repair'
      ;;
    live)
      mkdir "$repo/.build/crystal-upstream/mutex"
      printf '%s\n' "$$" > "$repo/.build/crystal-upstream/mutex/pid"
      PATH="$tmp/no-wait:$PATH" expect_error ensure
      [ "$(cat "$repo/.build/crystal-upstream/mutex/pid")" = "$$" ] || fail 'live owner mutex was removed'
      [ ! -e "$repo/src/a.cr" ] || fail 'live owner was bypassed'
      ;;
    mkdir)
      mkdir -p "$tmp/mkdir-fail"
      cat > "$tmp/mkdir-fail/mkdir" <<'FAIL_MKDIR'
#!/bin/sh
for arg do
  if [ "$arg" = "$FAIL_MUTEX" ]; then
    printf '%s\n' 'fixture: mutex mkdir denied' >&2
    exit 1
  fi
done
exec /bin/mkdir "$@"
FAIL_MKDIR
      cp "$tmp/no-wait/sleep" "$tmp/mkdir-fail/sleep"
      chmod +x "$tmp/mkdir-fail/mkdir"
      FAIL_MUTEX=$repo/.build/crystal-upstream/mutex
      export FAIL_MUTEX
      PATH="$tmp/mkdir-fail:$PATH" expect_error ensure
      [ -s "$tmp/err" ] || fail 'mkdir failure had no diagnostic'
      ! grep -Fq 'timed out waiting' "$tmp/err" || fail 'mkdir failure was reported as contention'
      ;;
  esac
}

invalid_pin() {
  mode=$1
  ready
  case $mode in
    blob)
      blob=$(git -C "$source_repo" rev-parse "$pin:src/b.cr")
      awk -F '\t' -v blob="$blob" 'BEGIN { OFS="\t" } $2 == "src/a.cr" { $1="100644 blob " blob } { print }' "$repo/crystal-upstream.lock" > "$tmp/invalid-lock"
      ;;
    mode)
      awk -F '\t' 'BEGIN { OFS="\t" } $2 == "src/a.cr" { sub(/^100644/, "100755", $1) } { print }' "$repo/crystal-upstream.lock" > "$tmp/invalid-lock"
      ;;
    duplicate)
      awk '!/^#/ && !added { print; added=1 } { print }' "$repo/crystal-upstream.lock" > "$tmp/invalid-lock"
      ;;
    absent)
      awk -F '\t' 'BEGIN { OFS="\t" } $2 == "src/a.cr" { $2="src/not-in-pin.cr" } { print }' "$repo/crystal-upstream.lock" > "$tmp/invalid-lock"
      ;;
  esac
  cp "$tmp/invalid-lock" "$repo/crystal-upstream.lock"
  rm "$repo/src/a.cr"
  expect_error ensure
  [ ! -e "$repo/src/a.cr" ] || fail 'invalid lock materialized a file'
  expect_error restore
  [ ! -e "$repo/src/a.cr" ] || fail 'restore accepted invalid lock'
}

archive_fixture() {
  ready
  oldrepo=$repo
  repo=$tmp/archive-fixture$fixture_number
  mkdir -p "$repo/scripts"
  cp "$tool" "$repo/scripts/crystal-upstream.sh"
  cp "$oldrepo/crystal-upstream.lock" "$repo/crystal-upstream.lock"
  cp "$oldrepo/.gitignore" "$repo/.gitignore"
  if [ "${1:-}" = repo ]; then git -c init.defaultBranch=main init -q "$repo"; fi
}

make_partial() {
  partial=$1
  omitted=$(git -C "$source_repo" rev-parse "$pin:src/a.cr")
  git -c init.defaultBranch=main init -q --bare "$partial"
  git -C "$source_repo" cat-file --batch-all-objects --batch-check='%(objectname) %(objecttype)' |
  while read -r oid kind; do
    [ "$oid" = "$omitted" ] && continue
    git -C "$source_repo" cat-file "$kind" "$oid" |
      git --git-dir="$partial" hash-object -t "$kind" -w --stdin >/dev/null
  done
  git --git-dir="$partial" cat-file -e "$pin^{commit}" || fail 'partial fixture lacks the commit'
  ! git --git-dir="$partial" cat-file -e "$omitted" 2>/dev/null || fail 'partial fixture still has the blob'
}

missing_source_objects() {
  mode=$1
  archive_fixture repo
  make_partial "$tmp/partial-$fixture_number.git"
  : > "$tmp/object-trace"
  case $mode in
    target)
      cp -R "$partial/objects/." "$repo/.git/objects/"
      IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" GIT_TRACE="$tmp/object-trace" capture ensure
      ;;
    target-promisor)
      cp -R "$partial/objects/." "$repo/.git/objects/"
      git -C "$repo" config remote.origin.url "file://$source_repo"
      git -C "$repo" config remote.origin.promisor true
      IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" GIT_TRACE="$tmp/object-trace" capture ensure
      ;;
    source)
      git --git-dir="$partial" config remote.origin.url "file://$source_repo"
      git --git-dir="$partial" config remote.origin.promisor true
      ln -s "$partial" "$repo/partial.git"
      ln -s "$source_repo" "$repo/complete"
      IYI_CRYSTAL_UPSTREAM_SOURCE='partial.git complete' GIT_TRACE="$tmp/object-trace" capture ensure
      ;;
    cache)
      IYI_CRYSTAL_UPSTREAM_CACHE="$partial" IYI_CRYSTAL_UPSTREAM_SOURCE="file://$source_repo" GIT_TRACE="$tmp/object-trace" capture ensure
      ;;
  esac
  [ "$status" -eq 0 ] || fail 'complete local source was not used'
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'complete source supplied wrong content'
  if [ "$mode" != cache ]; then
    ! grep -E 'built-in: git fetch|run_command:.*git fetch' "$tmp/object-trace" >/dev/null || fail 'a missing object triggered lazy fetching'
  fi
}

unsafe_restore() {
  mode=$1
  ready
  case $mode in
    directory|directory-changed)
      rm "$repo/src/a.cr"
      mkdir "$repo/src/a.cr"
      printf '%s\n' 'keep these notes' > "$repo/src/a.cr/notes"
      if [ "$mode" = directory-changed ]; then
        new_pin_lock
        expect_error ensure
      else
        expect_error restore src/a.cr
      fi
      [ "$(cat "$repo/src/a.cr/notes")" = 'keep these notes' ] || fail 'materialization removed a directory'
      ;;
    parent|parent-changed)
      mkdir "$tmp/outside-$fixture_number"
      printf '%s\n' 'outside data' > "$tmp/outside-$fixture_number/a.cr"
      mv "$repo/src" "$repo/src.original"
      ln -s "$tmp/outside-$fixture_number" "$repo/src"
      if [ "$mode" = parent-changed ]; then
        new_pin_lock
        expect_error ensure
      else
        expect_error restore src/a.cr
      fi
      [ -L "$repo/src" ] || fail 'materialization replaced a symlink parent'
      [ "$(cat "$tmp/outside-$fixture_number/a.cr")" = 'outside data' ] || fail 'materialization wrote through a symlink parent'
      ;;
  esac
}

inherited_alternates() {
  archive_fixture repo
  GIT_ALTERNATE_OBJECT_DIRECTORIES="$source_repo/.git/objects" IYI_CRYSTAL_UPSTREAM_SOURCE="$tmp/absent" expect_ok ensure
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'inherited alternate was not retained'
}

replacement_object() {
  ready
  oldblob=$(git -C "$source_repo" rev-parse "$pin:src/a.cr")
  replacement=$(printf '%s\n' 'replacement contents' | git -C "$repo" hash-object -w --stdin)
  git -C "$repo" replace "$oldblob" "$replacement"
  rm -rf "$repo/.build/crystal-upstream"
  rm "$repo/src/a.cr"
  expect_ok ensure
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'replacement blob was materialized'
  expect_ok check
}

fork_source() {
  saved_source=$source_repo
  saved_pin=$pin
  source_repo=$tmp/source-$1
  mkdir -p "$source_repo"
  git -c init.defaultBranch=main init -q "$source_repo"
  git -C "$saved_source" archive "$saved_pin" > "$tmp/fork-source.tar"
  (cd "$source_repo" && tar -xf "$tmp/fork-source.tar")
  git -C "$source_repo" add .
  git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm source
  pin=$(git -C "$source_repo" rev-parse HEAD)
}

restore_source() {
  source_repo=$saved_source
  pin=$saved_pin
}

unsafe_names() {
  fork_source unsafe
  for bad in 'src/a[1].cr' 'src/with"quote.cr' 'src/with space.cr' 'src/hash#name.cr' 'src/star*.cr' 'src/back\slash.cr' "$(printf 'src/nonascii-\303\251.cr')"; do
    printf '%s\n' 'unsafe fixture' > "$source_repo/$bad"
    git -C "$source_repo" add -- "$bad"
    git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm unsafe
    pin=$(git -C "$source_repo" rev-parse HEAD)
    fixture
    capture init "$pin"
    [ "$status" -eq 0 ] || fail 'unsafe-name fixture init failed'
    git -C "$repo" ls-files -z > "$tmp/tracked-before"
    cp "$repo/crystal-upstream.lock" "$tmp/lock-before"
    cp "$repo/.gitignore" "$tmp/ignore-before"
    expect_error take --all
    git -C "$repo" ls-files -z > "$tmp/tracked-after"
    cmp -s "$tmp/tracked-before" "$tmp/tracked-after" || fail 'unsafe take changed the index'
    cmp -s "$tmp/lock-before" "$repo/crystal-upstream.lock" || fail 'unsafe take changed the lock'
    cmp -s "$tmp/ignore-before" "$repo/.gitignore" || fail 'unsafe take changed the ignore file'
    expect_error take "$bad"
    git -C "$repo" ls-files -z > "$tmp/tracked-after"
    cmp -s "$tmp/tracked-before" "$tmp/tracked-after" || fail 'selected unsafe take changed the index'
    cmp -s "$tmp/lock-before" "$repo/crystal-upstream.lock" || fail 'selected unsafe take changed the lock'
    cmp -s "$tmp/ignore-before" "$repo/.gitignore" || fail 'selected unsafe take changed the ignore file'
    git -C "$source_repo" rm -q -- "$bad"
    git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm cleanup
  done
  restore_source
}

newline_operands() {
  mode=$1
  if [ "${2:-lf}" = cr ]; then
    path=$(printf 'src/a.cr\rsrc/b.cr')
  else
    path=$(printf 'src/a.cr\nsrc/b.cr')
  fi
  case $mode in
    take)
      fixture
      capture init "$pin"
      [ "$status" -eq 0 ] || fail 'newline fixture init failed'
      capture take "$path"
      [ "$status" -eq 2 ] || fail 'newline take was not a usage error'
      git -C "$repo" ls-files --error-unmatch src/a.cr src/b.cr >/dev/null 2>&1 || fail 'newline take untracked files'
      ;;
    restore)
      ready
      printf '%s\n' 'first edited' > "$repo/src/a.cr"
      printf '%s\n' 'second edited' > "$repo/src/b.cr"
      capture restore "$path"
      [ "$status" -eq 2 ] || fail 'newline restore was not a usage error'
      [ "$(cat "$repo/src/a.cr")" = 'first edited' ] && [ "$(cat "$repo/src/b.cr")" = 'second edited' ] || fail 'newline restore overwrote edits'
      ;;
    adopt)
      ready
      capture adopt "$path"
      [ "$status" -eq 2 ] || fail 'newline adopt was not a usage error'
      grep -Fq 'src/a.cr' "$repo/crystal-upstream.lock" && grep -Fq 'src/b.cr' "$repo/crystal-upstream.lock" || fail 'newline adopt changed the lock'
      ;;
  esac
}

crlf_ignore() {
  ready
  awk '{ printf "%s\r\n", $0 }' "$repo/.gitignore" > "$tmp/crlf-ignore"
  cp "$tmp/crlf-ignore" "$repo/.gitignore"
  expect_ok check
  capture adopt src/a.cr
  [ "$status" -eq 0 ] || fail 'adopt refused a CRLF ignore block'
  [ -f "$repo/src/a.cr" ] || fail 'adopt removed the file'
}

locale_take() {
  test_locale=
  for candidate in $(locale -a); do
    [ "$(printf 'Z\na\n' | LC_ALL="$candidate" sort 2>/dev/null | tr '\n' ' ')" = 'a Z ' ] || continue
    test_locale=$candidate
    break
  done
  if [ -z "$test_locale" ]; then
    # Some CI hosts install only C locales. Make the locale precondition
    # observable without assuming a particular locale is installed.
    mkdir -p "$tmp/locale-bin"
    EXERCISE_REAL_COMM=$(command -v comm)
    export EXERCISE_REAL_COMM
    cat > "$tmp/locale-bin/comm" <<'LOCALE_COMM'
#!/bin/sh
if [ "${LC_ALL:-}" != C ]; then
  printf '%s\n' 'fixture: comm did not use C collation' >&2
  exit 66
fi
exec "$EXERCISE_REAL_COMM" "$@"
LOCALE_COMM
    chmod +x "$tmp/locale-bin/comm"
  fi
  fork_source locale
  printf '%s\n' 'capital source' > "$source_repo/src/Z.cr"
  git -C "$source_repo" add src/Z.cr
  git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm locale
  pin=$(git -C "$source_repo" rev-parse HEAD)
  fixture
  capture init "$pin"
  [ "$status" -eq 0 ] || fail 'locale fixture init failed'
  printf '%s\n' 'edited locally' > "$repo/src/a.cr"
  if [ -n "$test_locale" ]; then
    LC_ALL="$test_locale" capture take --all
  else
    PATH="$tmp/locale-bin:$PATH" LC_ALL= capture take --all
  fi
  [ "$status" -eq 0 ] || fail 'take failed under non-C locale'
  git -C "$repo" ls-files --error-unmatch src/a.cr >/dev/null 2>&1 || fail 'take untracked an edited file under non-C locale'
  [ "$(cat "$repo/src/a.cr")" = 'edited locally' ] || fail 'locale take changed the edited file'
  restore_source
}

wrapper_revalidates() {
  ready
  mkdir -p "$repo/bin"
  cat > "$repo/.build/crystal" <<'CONSUMER'
#!/bin/sh
[ -f "$EXERCISE_REPO/src/a.cr" ] || exit 23
cat "$EXERCISE_REPO/src/a.cr"
CONSUMER
  chmod +x "$repo/.build/crystal"
  revert "$root/bin/crystal" "$repo/bin/crystal" \
    '[ -f "$CRYSTAL_ROOT/crystal-upstream.lock" ]; then' \
    '[ -f "$CRYSTAL_ROOT/crystal-upstream.lock" ] && [ ! -f "$CRYSTAL_DIR/crystal-upstream/lock" ]; then'
  chmod +x "$repo/bin/crystal"
  cp "$repo/crystal-upstream.lock" "$tmp/wrapper-lock"
  new_pin_lock
  status=0
  (cd "$repo" && EXERCISE_REPO="$repo" IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" ./bin/crystal) > "$tmp/out" 2> "$tmp/err" || status=$?
  [ "$status" -eq 0 ] && [ "$(cat "$tmp/out")" = 'alpha original' ] || fail 'old wrapper did not reproduce stale-pin failure'
  cp "$tmp/wrapper-lock" "$repo/crystal-upstream.lock"
  rm "$repo/src/a.cr"
  status=0
  (cd "$repo" && EXERCISE_REPO="$repo" IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" ./bin/crystal) > "$tmp/out" 2> "$tmp/err" || status=$?
  [ "$status" -eq 23 ] || fail 'old wrapper did not reproduce missing-file failure'
  cp "$root/bin/crystal" "$repo/bin/crystal"
  chmod +x "$repo/bin/crystal"
  status=0
  (cd "$repo" && EXERCISE_REPO="$repo" IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" ./bin/crystal) > "$tmp/out" 2> "$tmp/err" || status=$?
  [ "$status" -eq 0 ] && [ "$(cat "$tmp/out")" = 'alpha original' ] || fail 'current wrapper did not rehydrate before invoking consumer'
  new_pin_lock
  status=0
  (cd "$repo" && EXERCISE_REPO="$repo" IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" ./bin/crystal) > "$tmp/out" 2> "$tmp/err" || status=$?
  [ "$status" -eq 0 ] && [ "$(cat "$tmp/out")" = 'alpha upstream update' ] || fail 'current wrapper did not revalidate a changed pin'
}

windows_nested_alias() {
  outer=$tmp/enclosing
  archive="$outer/archive with 'space'"
  mkdir -p "$outer/scripts" "$archive/scripts"
  git -c init.defaultBranch=main init -q "$outer"
  printf '#!/bin/sh\nprintf "outer\\n" >> "%s"\nprintf "ok\\n"\n' "$tmp/alias-marker" > "$outer/scripts/crystal-upstream.sh"
  printf '#!/bin/sh\nprintf "archive\\n" >> "%s"\nprintf "ok\\n"\n' "$tmp/alias-marker" > "$archive/scripts/crystal-upstream.sh"
  printf 'probe: ; @:\n' > "$tmp/probe.mk"
  revert "$root/Makefile.win" "$archive/Makefile.win" \
    'alias.crystal-upstream=!sh" crystal-upstream "$(subst \,/,$(CURDIR))/scripts/crystal-upstream.sh" ensure)' \
    'alias.crystal-upstream=!sh scripts/crystal-upstream.sh" crystal-upstream)'
  status=0
  (cd "$archive" && make -s -f Makefile.win -f "$tmp/probe.mk" SHELL=/bin/sh probe) > "$tmp/out" 2> "$tmp/err" || status=$?
  [ "$status" -eq 0 ] && [ "$(cat "$tmp/alias-marker")" = outer ] || fail 'old Windows make alias did not reproduce the enclosing-repo error'
  : > "$tmp/alias-marker"
  cp "$root/Makefile.win" "$archive/Makefile.win"
  status=0
  (cd "$archive" && make -s -f Makefile.win -f "$tmp/probe.mk" SHELL=/bin/sh probe) > "$tmp/out" 2> "$tmp/err" || status=$?
  [ "$status" -eq 0 ] && [ "$(cat "$tmp/alias-marker")" = archive ] || fail 'current Windows make alias did not run in the archive'
}

cache_survives_clean() {
  archive_fixture repo
  IYI_CRYSTAL_UPSTREAM_SOURCE="file://$source_repo" expect_ok ensure
  rm -rf "$repo/.build"
  rm "$repo/src/a.cr"
  IYI_CRYSTAL_UPSTREAM_SOURCE="$tmp/absent" expect_ok ensure
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'default cache did not survive clean'
}

clean_cache_off() {
  ready
  mkdir -p "$repo/bin"
  cp "$root/bin/crystal" "$repo/bin/crystal"
  chmod +x "$repo/bin/crystal"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$tmp/cache-to-clean" > "$tmp/fake-crystal"
  chmod +x "$tmp/fake-crystal"
  for version in old current; do
    if [ "$version" = old ]; then
      revert "$root/Makefile" "$repo/Makefile" \
        'IYI_CRYSTAL_UPSTREAM=off ./bin/crystal env IYI_CACHE_DIR' \
        './bin/crystal env IYI_CACHE_DIR'
    else
      cp "$root/Makefile" "$repo/Makefile"
    fi
    rm -rf "$repo/.build"
    rm -f "$repo/src/a.cr"
    status=0
    (cd "$repo" && CRYSTAL="$tmp/fake-crystal" CRYSTAL_LIBRARY_PATH=fixture CRYSTAL_CONFIG_LIBRARY_PATH=fixture IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" make -n clean_cache) > "$tmp/out" 2> "$tmp/err" || status=$?
    [ "$status" -eq 0 ] || fail "$version clean_cache could not be evaluated"
    if [ "$version" = old ]; then
      [ -f "$repo/src/a.cr" ] || fail 'old clean_cache did not reproduce hydration'
    else
      [ ! -e "$repo/src/a.cr" ] && [ ! -e "$repo/.build/crystal-upstream" ] || fail 'clean_cache hydrated sources'
    fi
  done
}

empty_lock() {
  fixture
  capture init "$pin"
  [ "$status" -eq 0 ] || fail 'empty lock init failed'
  expect_ok ensure
  expect_ok ensure
}

source_path() {
  mode=$1
  archive_fixture repo
  case $mode in
    space)
      good="$tmp/repo-source with space"
      git -c init.defaultBranch=main init -q "$good"
      git -C "$good" fetch -q "$source_repo" "$pin"
      IYI_CRYSTAL_UPSTREAM_SOURCE="$good" expect_ok ensure
      ;;
    glob)
      good="$repo/source[1]"
      git -c init.defaultBranch=main init -q "$good"
      git -C "$good" fetch -q "$source_repo" "$pin"
      git -c init.defaultBranch=main init -q "$repo/source1"
      IYI_CRYSTAL_UPSTREAM_SOURCE='absent source[1]' expect_ok ensure
      ;;
  esac
  [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'literal source did not supply the file'
}

invalid_cache() {
  mode=$1
  archive_fixture repo
  if [ "$mode" = default ]; then
    cache=$(git -C "$repo" rev-parse --absolute-git-dir)/crystal-upstream/objects.git
    # Also corrupt the legacy default so the old-tool control exercises its cache.
    mkdir -p "$repo/.build/crystal-upstream/objects.git/objects"
  else
    cache=$tmp/invalid-custom.git
  fi
  mkdir -p "$cache/objects"
  printf '%s\n' 'corrupt fixture' > "$cache/not-a-repository"
  if [ "$mode" = default ]; then
    IYI_CRYSTAL_UPSTREAM_SOURCE="file://$source_repo" expect_ok ensure
    [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'default cache was not repaired'
  else
    IYI_CRYSTAL_UPSTREAM_CACHE="$cache" IYI_CRYSTAL_UPSTREAM_SOURCE="file://$source_repo" expect_error ensure
    grep -Fq "$cache" "$tmp/err" || fail 'invalid custom cache was not named'
    [ "$(cat "$cache/not-a-repository")" = 'corrupt fixture' ] || fail 'custom cache was modified'
  fi
}

timestamp_advance() {
  mode=$1
  ready
  touch -t 200501010101 "$repo/src/a.cr"
  cp -p "$repo/src/a.cr" "$tmp/time-reference"
  case $mode in
    restore)
      touch -r "$tmp/time-reference" "$repo/crystal-upstream.lock"
      printf '%s\n' 'modified source' > "$repo/src/a.cr"
      touch -r "$tmp/time-reference" "$repo/src/a.cr"
      expect_ok restore src/a.cr
      [ "$(cat "$repo/src/a.cr")" = 'alpha original' ] || fail 'restore wrote wrong content'
      ;;
    changed)
      new_pin_lock
      expect_ok ensure
      [ "$(cat "$repo/src/a.cr")" = 'alpha upstream update' ] || fail 'changed pin wrote wrong content'
      ;;
  esac
  [ "$repo/src/a.cr" -nt "$tmp/time-reference" ] || fail 'rewritten source mtime did not advance'
}

stat_equal_edit() {
  mode=$1
  ready
  git -C "$repo" config core.trustctime false
  git -C "$repo" config core.checkStat minimal
  rm -rf "$repo/.build/crystal-upstream"
  expect_ok ensure
  cp -p "$repo/src/a.cr" "$tmp/stat-reference"
  printf '%s\n' 'omega modified' > "$repo/src/a.cr"
  touch -r "$tmp/stat-reference" "$repo/src/a.cr"
  [ "$(wc -c < "$repo/src/a.cr")" -eq "$(wc -c < "$tmp/stat-reference")" ] || fail 'stat fixture length differs'
  if [ "$mode" = changed ]; then new_pin_lock; fi
  expect_error ensure
  grep -Fq 'src/a.cr' "$tmp/err" || fail 'stat-equal edit not identified'
  [ "$(cat "$repo/src/a.cr")" = 'omega modified' ] || fail 'stat-equal edit was overwritten'
}

run_new_cases() {
  run_case publish-ensure publication_failure ensure
  run_case publish-restore publication_failure restore
  run_case tracked-fast tracked_intersection fast
  run_case tracked-keep tracked_intersection keep
  run_case tracked-restore tracked_intersection restore
  run_case tracked-changed tracked_intersection changed
  run_case retired-clean retired_path clean
  run_case retired-edited retired_path edited
  run_case retired-adopt retired_path adopt
  run_case retired-tracked retired_path tracked
  run_case git-settings weak_git_settings
  run_case mutex-dead mutex_case dead
  run_case mutex-ownerless mutex_case ownerless
  run_case mutex-ownerless-live mutex_case ownerless-live
  run_case mutex-live mutex_case live
  run_case mutex-mkdir mutex_case mkdir
  run_case pin-blob invalid_pin blob
  run_case pin-mode invalid_pin mode
  run_case pin-duplicate invalid_pin duplicate
  run_case pin-absent invalid_pin absent
  run_case objects-target missing_source_objects target
  run_case objects-target-promisor missing_source_objects target-promisor
  run_case objects-source missing_source_objects source
  run_case objects-cache missing_source_objects cache
  run_case restore-directory unsafe_restore directory
  run_case restore-symlink-parent unsafe_restore parent
  run_case changed-directory unsafe_restore directory-changed
  run_case changed-symlink-parent unsafe_restore parent-changed
  run_case nested-windows-alias windows_nested_alias
  run_case inherited-alternates inherited_alternates
  run_case replacement-object replacement_object
  run_case unsafe-names unsafe_names
  run_case newline-take newline_operands take
  run_case newline-restore newline_operands restore
  run_case newline-adopt newline_operands adopt
  run_case carriage-take newline_operands take cr
  run_case carriage-restore newline_operands restore cr
  run_case carriage-adopt newline_operands adopt cr
  run_case crlf-ignore crlf_ignore
  run_case locale-take locale_take
  run_case wrapper-revalidates wrapper_revalidates
  run_case cache-survives-clean cache_survives_clean
  run_case clean-cache-off clean_cache_off
  run_case empty-lock empty_lock
  run_case source-space source_path space
  run_case source-glob source_path glob
  run_case default-cache-corrupt invalid_cache default
  run_case custom-cache-corrupt invalid_cache custom
  run_case timestamp-restore timestamp_advance restore
  run_case timestamp-changed timestamp_advance changed
  run_case stat-equal-fast stat_equal_edit fast
  run_case stat-equal-changed stat_equal_edit changed
}

if [ -n "$selected" ]; then
  run_new_cases
  printf 'Unknown exercise case: %s\n' "$selected" >&2
  exit 2
fi

fixture
scenario 'no lock is inert'
expect_ok
[ ! -e "$repo/.build" ] && [ ! -e "$repo/crystal-upstream.lock" ] || fail 'ensure wrote state'
pass

scenario 'off is inert with a lock'
printf '%s\n' '# invalid lock' > "$repo/crystal-upstream.lock"
(IYI_CRYSTAL_UPSTREAM=off expect_ok ensure)
[ ! -e "$repo/.build" ] && [ "$(awk 'NR == 1 { print }' "$repo/crystal-upstream.lock")" = '# invalid lock' ] || fail 'off wrote state or changed the lock'
rm "$repo/crystal-upstream.lock"
pass

scenario 'init and duplicate init refusal'
capture init "$pin"
[ "$status" -eq 0 ] && [ ! -s "$tmp/out" ] || fail 'init failed'
expect_error init "$pin"
grep -Fq 'already exists' "$tmp/err" || fail 'missing existing-lock diagnostic'
pass

scenario 'take all leaves edits and out-of-scope files'
capture take --all
[ "$status" -eq 0 ] && [ "$(awk 'NR == 1 { print }' "$tmp/out")" = 'took 5 files' ] || fail 'unexpected take result'
for path in src/a.cr src/b.cr src/exec.sh src/link.cr spec/z_spec.cr; do
  ! git -C "$repo" ls-files --error-unmatch "$path" >/dev/null 2>&1 || fail "still tracked: $path"
  [ -e "$repo/$path" ] || [ -L "$repo/$path" ] || fail "removed from disk: $path"
done
for path in src/changed.cr src/dirty.cr src/compiler/own.cr doc/own.md; do
  git -C "$repo" ls-files --error-unmatch "$path" >/dev/null 2>&1 || fail "lost tracked file: $path"
done
[ "$(awk 'NR == 1 { print }' "$repo/src/dirty.cr")" = 'local edit' ] || fail 'changed local edit'
pass

scenario 'check catches a tracked identical file'
check_problem 'tracked file matches the pin, run take: src/dirty.cr'
git -C "$repo" add src/dirty.cr
expect_ok check
pass

scenario 'missing files keep lock time and modes'
touch -t 200101010101 "$repo/crystal-upstream.lock"
rm "$repo/src/a.cr" "$repo/src/exec.sh" "$repo/src/link.cr" "$repo/spec/z_spec.cr"
expect_ok ensure
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'missing file content differs'
[ -L "$repo/src/link.cr" ] && [ "$(readlink "$repo/src/link.cr")" = a.cr ] || fail 'symlink was not restored'
[ -x "$repo/src/exec.sh" ] || fail 'executable bit was not restored'
[ ! "$repo/src/a.cr" -nt "$repo/crystal-upstream.lock" ] && [ ! "$repo/crystal-upstream.lock" -nt "$repo/src/a.cr" ] || fail 'missing file mtime differs from lock'
pass

scenario 'second ensure uses fast path'
mkdir -p "$tmp/fast-bin"
cat > "$tmp/fast-bin/git" <<'FAST'
#!/bin/sh
for arg do
  case $arg in cat-file|fetch|checkout-index|update-index) exit 66 ;; esac
done
exec "$real_git" "$@"
FAST
chmod +x "$tmp/fast-bin/git"
(PATH="$tmp/fast-bin:$PATH" expect_ok ensure)
pass

scenario 'edit refused'
printf '%s\n' 'edited by contributor' > "$repo/src/a.cr"
expect_error ensure
grep -Fq "crystal-upstream: these files come unchanged from Crystal $pin and git does not track them, so an edit to them is in no commit and no CI run sees it:" "$tmp/err" || fail 'missing refusal message'
grep -Fq 'scripts/crystal-upstream.sh adopt <path>' "$tmp/err" || fail 'missing adopt command'
grep -Fq 'scripts/crystal-upstream.sh restore' "$tmp/err" || fail 'missing restore command'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'edited by contributor' ] || fail 'edit was overwritten'
pass

scenario 'edit refused after state removal'
rm -rf "$repo/.build/crystal-upstream"
expect_error ensure
grep -Fq 'src/a.cr' "$tmp/err" || fail 'missing edited path'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'edited by contributor' ] || fail 'edit was overwritten after state removal'
pass

scenario 'keep permits edits with a warning'
(IYI_CRYSTAL_UPSTREAM_EDITS=keep expect_ok ensure)
grep -Fq 'warning:' "$tmp/err" || fail 'missing warning'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'edited by contributor' ] || fail 'keep overwrote the edit'
pass

scenario 'restore one and all with fresh times'
expect_ok restore src/a.cr
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'restore did not write the pin'
[ "$repo/src/a.cr" -nt "$repo/crystal-upstream.lock" ] || fail 'restore kept the old mtime'
printf '%s\n' 'another edit' > "$repo/src/b.cr"
expect_ok restore
[ "$(awk 'NR == 1 { print }' "$repo/src/b.cr")" = 'beta original' ] || fail 'restore all missed an edit'
expect_ok ensure
pass

scenario 'restore and adopt refuse unknown paths'
expect_error restore src/missing.cr
grep -Fq 'path is not in the lock: src/missing.cr' "$tmp/err" || fail 'missing restore refusal'
expect_error adopt src/missing.cr
grep -Fq 'path is not in the lock: src/missing.cr' "$tmp/err" || fail 'missing adopt refusal'
pass

scenario 'adopt preserves the file and changes both lists'
printf '%s\n' 'iyi version' > "$repo/src/b.cr"
capture adopt src/b.cr
[ "$status" -eq 0 ] && [ "$(awk 'NR == 1 { print }' "$tmp/out")" = "src/b.cr: now iyi's. git add src/b.cr to track it." ] || fail 'unexpected adopt result'
! grep -Fq 'src/b.cr' "$repo/crystal-upstream.lock" || fail 'adopt left the lock entry'
! grep -Fxq '/src/b.cr' "$repo/.gitignore" || fail 'adopt left the ignore entry'
[ "$(awk 'NR == 1 { print }' "$repo/src/b.cr")" = 'iyi version' ] || fail 'adopt changed the file'
git -C "$repo" add src/b.cr
expect_ok ensure
expect_ok check
pass

scenario 'take selected files and refuse nonmatches'
fixture
capture init "$pin"
[ "$status" -eq 0 ] || fail 'init failed'
capture take src/a.cr
[ "$status" -eq 0 ] && [ "$(awk 'NR == 1 { print }' "$tmp/out")" = 'took 1 files' ] || fail 'selected take failed'
expect_error take src/dirty.cr
grep -Fq 'not an unchanged tracked in-scope file: src/dirty.cr' "$tmp/err" || fail 'dirty file was not refused'
expect_error take src/changed.cr
grep -Fq 'not an unchanged tracked in-scope file: src/changed.cr' "$tmp/err" || fail 'staged change was not refused'
expect_error take src/compiler/own.cr
grep -Fq 'not an unchanged tracked in-scope file: src/compiler/own.cr' "$tmp/err" || fail 'compiler path was not refused'
expect_error take doc/own.md
grep -Fq 'not an unchanged tracked in-scope file: doc/own.md' "$tmp/err" || fail 'documentation path was not refused'
git -C "$repo" ls-files --error-unmatch src/dirty.cr src/changed.cr src/compiler/own.cr doc/own.md >/dev/null 2>&1 || fail 'refused file was untracked'
pass

scenario 'changed pin rewrites an unchanged old blob'
ready
new_pin_lock
expect_ok ensure
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha upstream update' ] || fail 'changed pin did not update the file'
[ "$(awk 'NR == 1 { print }' "$repo/src/b.cr")" = 'beta upstream update' ] || fail 'changed pin did not update the second file'
[ "$repo/src/a.cr" -nt "$repo/crystal-upstream.lock" ] || fail 'changed entry did not get a fresh mtime'
expect_ok check
pass

scenario 'changed pin refuses a local edit'
ready
printf '%s\n' 'local change survives' > "$repo/src/a.cr"
new_pin_lock
expect_error ensure
grep -Fq 'src/a.cr' "$tmp/err" || fail 'missing edited path'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'local change survives' ] || fail 'changed pin overwrote a local edit'
[ "$(awk 'NR == 1 { print }' "$repo/src/b.cr")" = 'beta original' ] || fail 'refusal changed another file'
pass

scenario 'partial restore preserves another changed entry baseline'
ready
printf '%s\n' 'local change survives' > "$repo/src/a.cr"
new_pin_lock
expect_ok restore spec/z_spec.cr
expect_error ensure
grep -Fq 'src/a.cr' "$tmp/err" || fail 'partial restore lost the old baseline'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'local change survives' ] || fail 'partial restore changed another file'
expect_ok restore src/a.cr
expect_ok ensure
[ "$(awk 'NR == 1 { print }' "$repo/src/b.cr")" = 'beta upstream update' ] || fail 'partial restore lost the other upstream change'
pass

scenario 'restore preserves other edits after state removal'
ready
printf '%s\n' 'first local edit' > "$repo/src/a.cr"
printf '%s\n' 'second local edit' > "$repo/src/b.cr"
rm -rf "$repo/.build/crystal-upstream"
expect_ok restore src/a.cr
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'restore did not recover the selected file'
expect_error ensure
grep -Fq 'src/b.cr' "$tmp/err" || fail 'restore hid the other edit'
[ "$(awk 'NR == 1 { print }' "$repo/src/b.cr")" = 'second local edit' ] || fail 'restore changed the other edit'
pass

scenario 'changed link and executable are refused'
ready
rm "$repo/src/link.cr"
ln -s b.cr "$repo/src/link.cr"
expect_error ensure
grep -Fq 'src/link.cr' "$tmp/err" || fail 'changed link was not refused'
expect_ok restore src/link.cr
chmod -x "$repo/src/exec.sh"
expect_error ensure
grep -Fq 'src/exec.sh' "$tmp/err" || fail 'changed mode was not refused'
expect_ok restore src/exec.sh
rm "$repo/src/a.cr"
ln -s b.cr "$repo/src/a.cr"
expect_error ensure
grep -Fq 'src/a.cr' "$tmp/err" || fail 'changed file type was not refused'
pass

scenario 'local repository objects precede the cache and source'
ready
rm -rf "$repo/.build/crystal-upstream"
rm "$repo/src/a.cr"
(IYI_CRYSTAL_UPSTREAM_SOURCE="$tmp/absent" IYI_CRYSTAL_UPSTREAM_CACHE="$tmp/unneeded-cache.git" expect_ok ensure)
[ ! -e "$tmp/unneeded-cache.git" ] || fail 'full repository unnecessarily created a cache'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'repository did not supply the file'
pass

scenario 'promisor repository uses another object source'
ready
git -C "$repo" config remote.fixture.promisor true
rm -rf "$repo/.build/crystal-upstream"
rm "$repo/src/a.cr"
(IYI_CRYSTAL_UPSTREAM_SOURCE="$tmp/absent" IYI_CRYSTAL_UPSTREAM_CACHE="$tmp/promisor-cache.git" expect_error ensure)
grep -Fq 'could not be fetched' "$tmp/err" || fail 'promisor repository was trusted as a complete source'
(IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" IYI_CRYSTAL_UPSTREAM_CACHE="$tmp/promisor-cache.git" expect_ok ensure)
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'local alternate did not serve the promisor repository'
pass

scenario 'cache serves a tree with no git directory'
ready
archive=$tmp/archive
mkdir -p "$archive/scripts"
cp "$tool" "$archive/scripts/crystal-upstream.sh"
cp "$repo/crystal-upstream.lock" "$archive/crystal-upstream.lock"
cp "$repo/.gitignore" "$archive/.gitignore"
cache=$tmp/ready-cache.git
git -c init.defaultBranch=main init -q --bare "$cache"
git --git-dir="$cache" fetch -q "$source_repo" "$pin"
repo=$archive
(IYI_CRYSTAL_UPSTREAM_SOURCE="$tmp/absent" IYI_CRYSTAL_UPSTREAM_CACHE="$cache" expect_ok ensure)
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'cache did not restore the file'
[ -L "$repo/src/link.cr" ] && [ -x "$repo/src/exec.sh" ] || fail 'cache lost file modes'
pass

scenario 'local source supplies objects to another repository'
ready
archive=$tmp/local-source
mkdir -p "$archive/scripts"
git -c init.defaultBranch=main init -q "$archive"
cp "$tool" "$archive/scripts/crystal-upstream.sh"
cp "$repo/crystal-upstream.lock" "$archive/crystal-upstream.lock"
cp "$repo/.gitignore" "$archive/.gitignore"
repo=$archive
(IYI_CRYSTAL_UPSTREAM_SOURCE="$source_repo" IYI_CRYSTAL_UPSTREAM_CACHE="$tmp/unused-cache.git" expect_ok ensure)
[ ! -e "$tmp/unused-cache.git" ] || fail 'local source unnecessarily filled the cache'
[ "$(awk 'NR == 1 { print }' "$repo/src/a.cr")" = 'alpha original' ] || fail 'local source did not restore the file'
pass

scenario 'URL source fills a custom cache'
ready
archive=$tmp/url-source
mkdir -p "$archive/scripts"
cp "$tool" "$archive/scripts/crystal-upstream.sh"
cp "$repo/crystal-upstream.lock" "$archive/crystal-upstream.lock"
cp "$repo/.gitignore" "$archive/.gitignore"
repo=$archive
cache=$tmp/custom-cache.git
(IYI_CRYSTAL_UPSTREAM_SOURCE="file://$source_repo" IYI_CRYSTAL_UPSTREAM_CACHE="$cache" expect_ok ensure)
git --git-dir="$cache" cat-file -e "$pin^{commit}" || fail 'custom cache lacks the pin'
pass

scenario 'unreachable source reports exactly two lines'
ready
archive=$tmp/offline
mkdir -p "$archive/scripts" "$tmp/no-wait"
cp "$tool" "$archive/scripts/crystal-upstream.sh"
cp "$repo/crystal-upstream.lock" "$archive/crystal-upstream.lock"
cp "$repo/.gitignore" "$archive/.gitignore"
printf '#!/bin/sh\nexit 0\n' > "$tmp/no-wait/sleep"
chmod +x "$tmp/no-wait/sleep"
repo=$archive
count=$(awk '!/^#/ { n++ } END { print n+0 }' "$repo/crystal-upstream.lock")
(PATH="$tmp/no-wait:$PATH" IYI_CRYSTAL_UPSTREAM_SOURCE="file://$tmp/absent" IYI_CRYSTAL_UPSTREAM_CACHE="$tmp/empty-cache.git" expect_error ensure)
printf 'crystal-upstream: %s files under src/ and spec/ come from Crystal commit %s, and it could not be fetched.\n' "$count" "$pin" > "$tmp/expected"
printf '%s\n' '  Online, run the same command again. Offline, set IYI_CRYSTAL_UPSTREAM_SOURCE to a git repository that has that commit (a clone of iyilang/iyi or crystal-lang/crystal), or IYI_CRYSTAL_UPSTREAM_CACHE to a cache filled while online.' >> "$tmp/expected"
cmp -s "$tmp/expected" "$tmp/err" || fail 'offline message differs'
pass

scenario 'default URLs are retried in order'
ready
archive=$tmp/default-source
mkdir -p "$archive/scripts" "$tmp/fetch-bin"
cp "$tool" "$archive/scripts/crystal-upstream.sh"
cp "$repo/crystal-upstream.lock" "$archive/crystal-upstream.lock"
cp "$repo/.gitignore" "$archive/.gitignore"
cp "$tmp/no-wait/sleep" "$tmp/fetch-bin/sleep"
cat > "$tmp/fetch-bin/git" <<'FETCH'
#!/bin/sh
for arg do
  if [ "$arg" = fetch ]; then
    printf '%s\n' "$*" >> "$FETCH_LOG"
    exit 1
  fi
done
exec "$real_git" "$@"
FETCH
chmod +x "$tmp/fetch-bin/git"
FETCH_LOG=$tmp/fetch-log
export FETCH_LOG
repo=$archive
(PATH="$tmp/fetch-bin:$PATH" IYI_CRYSTAL_UPSTREAM_SOURCE= IYI_CRYSTAL_UPSTREAM_CACHE="$tmp/default-cache.git" expect_error ensure)
awk '
  NR <= 3 && index($0, "https://github.com/iyilang/iyi.git") == 0 { bad=1 }
  NR > 3 && index($0, "https://github.com/crystal-lang/crystal.git") == 0 { bad=1 }
  END { if (NR != 6 || bad) exit 1 }
' "$FETCH_LOG" || fail 'default fetches differ in number or order'
pass

scenario 'concurrent ensure runs both succeed'
ready
rm -rf "$repo/.build/crystal-upstream"
rm "$repo/src/a.cr" "$repo/src/b.cr" "$repo/src/link.cr"
run ensure > "$tmp/concurrent-a.out" 2> "$tmp/concurrent-a.err" & first=$!
run ensure > "$tmp/concurrent-b.out" 2> "$tmp/concurrent-b.err" & second=$!
status=0
wait "$first" || status=$?
wait "$second" || status=$?
[ "$status" -eq 0 ] || fail 'concurrent ensure failed'
[ "$(awk 'NR == 1 { print } END { if (NR != 1) print "extra" }' "$tmp/concurrent-a.out")" = ok ] || fail 'first ensure did not print ok'
[ "$(awk 'NR == 1 { print } END { if (NR != 1) print "extra" }' "$tmp/concurrent-b.out")" = ok ] || fail 'second ensure did not print ok'
[ ! -e "$repo/.build/crystal-upstream/mutex" ] || fail 'mutex was left behind'
pass

scenario 'occupied mutex times out without removing its owner'
ready
rm "$repo/.build/crystal-upstream/index"
mkdir "$repo/.build/crystal-upstream/mutex"
printf '%s\n' "$$" > "$repo/.build/crystal-upstream/mutex/pid"
(PATH="$tmp/no-wait:$PATH" expect_error ensure)
grep -Fq 'timed out waiting for ' "$tmp/err" && grep -Fq 'if its owner is not running, remove that directory and retry' "$tmp/err" || fail 'missing timeout diagnostic'
grep -Fq "$repo/.build/crystal-upstream/mutex" "$tmp/err" || fail 'timeout did not identify the lock'
[ "$(awk 'NR == 1 { print }' "$repo/.build/crystal-upstream/mutex/pid")" = "$$" ] || fail 'removed another owner mutex'
rm -rf "$repo/.build/crystal-upstream/mutex"
pass

scenario 'check refuses missing and duplicate commit headers'
ready
copy_baseline
awk '!/^# commit / { print }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
check_problem 'lock must have exactly one commit line'
restore_baseline
awk '/^# commit / { print } { print }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
check_problem 'lock must have exactly one commit line'
restore_baseline
pass

scenario 'check refuses malformed entries'
awk 'BEGIN { added=0 } !/^#/ && !added { print "not an index line"; added=1 } { print }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
check_problem 'invalid lock entry: not an index line'
restore_baseline
pass

scenario 'check refuses a wrong blob or mode'
other_blob=$(git -C "$source_repo" rev-parse "$pin:src/b.cr")
awk -F '\t' -v blob="$other_blob" 'BEGIN { OFS="\t" } $2 == "src/a.cr" { $1="100644 blob " blob } { print }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
check_problem 'lock entry does not match the pin: src/a.cr'
restore_baseline
awk -F '\t' 'BEGIN { OFS="\t" } $2 == "src/a.cr" { sub(/^100644/, "100755", $1) } { print }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
check_problem 'lock entry does not match the pin: src/a.cr'
restore_baseline
pass

scenario 'check refuses unsorted paths'
awk '/^#/ { print; next } { entry[++n]=$0 } END { for (i=n; i>0; i--) print entry[i] }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
sync_block
check_problem 'lock paths are not sorted'
restore_baseline
pass

scenario 'check refuses duplicate paths'
awk '!/^#/ && !added { print; added=1 } { print }' "$tmp/baseline-lock" > "$repo/crystal-upstream.lock"
sync_block
check_problem 'duplicate lock path:'
restore_baseline
pass

scenario 'check refuses out-of-scope paths'
git -C "$repo" rm -q --cached -- src/compiler/own.cr
{ awk '/^#/ { print }' "$tmp/baseline-lock"; { awk '!/^#/ { print }' "$tmp/baseline-lock"; git -C "$source_repo" ls-tree "$pin" -- src/compiler/own.cr; } | LC_ALL=C sort -t "$(printf '\t')" -k2; } > "$repo/crystal-upstream.lock"
sync_block
check_problem 'out-of-scope lock path: src/compiler/own.cr'
restore_baseline
git -C "$repo" add src/compiler/own.cr
pass

scenario 'check refuses tracked lock paths'
printf '%s\n' 'tracked fork edit' > "$repo/src/a.cr"
git -C "$repo" add -f src/a.cr
check_problem 'lock path is tracked: src/a.cr'
git -C "$repo" rm -q --cached -- src/a.cr
expect_ok restore src/a.cr
restore_baseline
pass

scenario 'check refuses a mismatched ignore block'
awk '$0 != "/src/a.cr" { print }' "$tmp/baseline-ignore" > "$repo/.gitignore"
check_problem '.gitignore block does not match the lock'
restore_baseline
pass

scenario 'check refuses a tracked file identical to the pin'
git -C "$source_repo" show "$pin:src/dirty.cr" > "$repo/src/dirty.cr"
git -C "$repo" add src/dirty.cr
check_problem 'tracked file matches the pin, run take: src/dirty.cr'
printf '%s\n' 'local edit' > "$repo/src/dirty.cr"
git -C "$repo" add src/dirty.cr
expect_ok check
pass

scenario 'usage errors and missing lock are refused'
capture unknown
[ "$status" -eq 2 ] || fail 'unknown command did not exit 2'
capture ensure extra
[ "$status" -eq 2 ] || fail 'extra ensure argument did not exit 2'
capture adopt
[ "$status" -eq 2 ] || fail 'missing adopt argument did not exit 2'
capture take --all src/a.cr
[ "$status" -eq 2 ] || fail 'invalid take arguments did not exit 2'
rm "$repo/crystal-upstream.lock"
expect_error check
grep -Fq 'crystal-upstream.lock is missing' "$tmp/err" || fail 'missing-lock check diagnostic absent'
expect_error restore
grep -Fq 'crystal-upstream.lock is missing' "$tmp/err" || fail 'missing-lock restore diagnostic absent'
capture init invalid
[ "$status" -eq 2 ] || fail 'invalid pin did not exit 2'
pass

run_new_cases

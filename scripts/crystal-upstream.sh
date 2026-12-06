#!/bin/sh
set -eu
LC_ALL=C
GIT_NO_REPLACE_OBJECTS=1
GIT_NO_LAZY_FETCH=1
GIT_TERMINAL_PROMPT=0
GIT_OPTIONAL_LOCKS=0
export GIT_OPTIONAL_LOCKS
export LC_ALL GIT_NO_REPLACE_OBJECTS GIT_NO_LAZY_FETCH GIT_TERMINAL_PROMPT
inherited_alternates=${GIT_ALTERNATE_OBJECT_DIRECTORIES-}
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE GIT_PREFIX
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS

git() {
  command git -c core.ignoreStat=false -c core.checkStat=default -c core.trustctime=true \
    -c core.fsmonitor=false -c core.splitIndex=false -c core.sparseCheckout=false \
    -c index.sparse=false -c index.skipHash=false -c diff.ignoreSubmodules=none "$@"
}

case $0 in
  */*) script_dir=${0%/*} ;;
  *) script_dir=. ;;
esac
root=$(CDPATH= cd "$script_dir/.." && pwd -P)
cd "$root"
lock=$root/crystal-upstream.lock
state=$root/.build/crystal-upstream
mutex=$state/mutex
custom_cache=0
if [ -n "${IYI_CRYSTAL_UPSTREAM_CACHE:-}" ]; then custom_cache=1; fi

action=${1:-ensure}
if [ "$#" -gt 0 ]; then shift; fi
usage() {
  printf '%s\n' 'usage: crystal-upstream.sh [ensure | restore [path...] | adopt path... | take --all | take path... | init sha | check]' >&2
  exit 2
}
newline='
'
carriage_return=$(printf '\r')
for operand do
  case $operand in *"$newline"* | *"$carriage_return"*) usage ;; esac
done
case $action in
  ensure | check) [ "$#" -eq 0 ] || usage ;;
  restore) ;;
  adopt) [ "$#" -gt 0 ] || usage ;;
  take) [ "$#" -gt 0 ] || usage
    if [ "$1" = --all ]; then [ "$#" -eq 1 ] || usage; fi ;;
  init) [ "$#" -eq 1 ] || usage ;;
  *) usage ;;
esac

if [ "$action" = ensure ] && { [ "${IYI_CRYSTAL_UPSTREAM:-}" = off ] || [ ! -f "$lock" ]; }; then
  printf '%s\n' ok
  exit 0
fi

native_dir() {
  (CDPATH= cd "$1" && { pwd -W 2>/dev/null || pwd -P; })
}
gitroot=$(native_dir "$root")
repo=0
gitdir=
if top=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null) &&
   top=$(CDPATH= cd "$top" && pwd -P) && [ "$top" = "$root" ]; then
  repo=1
  gitdir=$(git -C "$root" rev-parse --absolute-git-dir)
  if [ "$custom_cache" -eq 0 ]; then
    common=$(git -C "$root" rev-parse --git-common-dir)
    case $common in /* | [A-Za-z]:/*) ;; *) common=$root/$common ;; esac
    common=$(CDPATH= cd "$common" && pwd -P)
    cache=$common/crystal-upstream/objects.git
  fi
else
  cache=$state/objects.git
fi
if [ "$custom_cache" -eq 1 ]; then
  cache=$IYI_CRYSTAL_UPSTREAM_CACHE
  case $cache in /* | [A-Za-z]:/*) ;; *) cache=$root/$cache ;; esac
fi
mkdir -p "$state"
gitstate=$(native_dir "$state")
index=$gitstate/index
alternates=$inherited_alternates
if [ "$repo" -eq 0 ]; then
  gitdir=$cache
fi
# The variables git must see are exported in a subshell, here and in
# candidate_git. An assignment written before a call to a shell function
# reaches the commands that function runs in bash and in dash 0.5.12, and
# stays a shell variable in dash 0.5.10, which is /bin/sh on Ubuntu 20.04.
# There `git`, a function in this file, ran without any of them: on the
# checkout's own index, which it emptied and filled from the lock.
run_index() {
  (
    GIT_DIR=$gitdir GIT_WORK_TREE=$gitroot GIT_INDEX_FILE=$index
    GIT_ALTERNATE_OBJECT_DIRECTORIES=$alternates
    export GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_ALTERNATE_OBJECT_DIRECTORIES
    git "$@"
  )
}

tracking_clean() {
  [ "$repo" -eq 1 ] || return 0
  {
    if git -C "$root" -c core.quotepath=false ls-files -- src spec 2>/dev/null; then
      printf '%s\n' '__git_ok__'
    else
      printf '%s\n' '__git_failed__'
    fi
  } | awk -F '\t' '
    FILENAME == ARGV[1] { if ($0 !~ /^#/) locked[$2]=1; next }
    $0 == "__git_ok__" { ok=1; next }
    $0 in locked { bad=1 }
    END { exit (!ok || bad) }
  ' "$lock" -
}
fast_path() {
  [ -f "$state/safe" ] && [ -f "$state/index" ] && [ -f "$state/lock" ] || return 1
  cmp -s "$lock" "$state/lock" || return 1
  tracking_clean &
  tracking_pid=$!
  result=0
  run_index diff-files --quiet 2>/dev/null || result=1
  wait "$tracking_pid" || result=1
  [ "$result" -eq 0 ] && [ -f "$state/safe" ] && cmp -s "$lock" "$state/lock"
}
if [ "$action" = ensure ] && fast_path; then
  printf '%s\n' ok
  exit 0
fi

read_pid() {
  pid=
  if [ -r "$1" ]; then IFS= read -r pid < "$1" || :; fi
  case $pid in '' | *[!0-9]*) pid= ;; esac
}
owner_alive() {
  if reason=$(kill -0 "$1" 2>&1); then return 0; fi
  case $reason in *[Pp]ermitt* | *[Pp]ermission*) return 0 ;; esac
  return 1
}
release() {
  read_pid "$mutex/pid"
  if [ "$pid" = "$$" ]; then rm -rf "$mutex"; fi
  read_pid "$state/mutex.reap/pid"
  if [ "$pid" = "$$" ]; then rm -rf "$state/mutex.reap"; fi
}
acquire() {
  attempts=0
  ownerless=0
  reaperless=0
  absent=0
  owner_inode=
  trap release 0
  trap 'exit 1' 1 2 15
  while :; do
    if [ -d "$state/mutex.reap" ]; then
      read_pid "$state/mutex.reap/pid"
      if [ -n "$pid" ]; then
        reaperless=0
        if ! owner_alive "$pid"; then rm -rf "$state/mutex.reap"; fi
      else
        reaperless=$((reaperless + 1))
        if [ "$reaperless" -ge 3 ]; then rm -rf "$state/mutex.reap"; reaperless=0; fi
      fi
      if [ "$attempts" -ge 60 ]; then
        printf 'crystal-upstream: timed out waiting for %s; if its owner is not running, remove that directory and retry.\n' "$state/mutex.reap" >&2
        exit 1
      fi
      attempts=$((attempts + 1))
      sleep 1
      continue
    fi
    if reason=$(mkdir "$mutex" 2>&1); then
      printf '%s\n' "$$" > "$mutex/pid"
      if [ -d "$state/mutex.reap" ]; then
        rm -rf "$mutex"
        sleep 1
        continue
      fi
      break
    fi
    if [ ! -d "$mutex" ]; then
      if [ "$absent" -eq 0 ] && [ ! -e "$mutex" ]; then absent=1; continue; fi
      printf 'crystal-upstream: cannot create state lock %s: %s\n' "$mutex" "$reason" >&2
      exit 1
    fi
    absent=0
    read_pid "$mutex/pid"
    observed=$pid
    stale=0
    if [ -n "$observed" ]; then
      ownerless=0
      owner_inode=
      if ! owner_alive "$observed"; then stale=1; fi
    else
      current_inode=$(ls -di "$mutex" 2>/dev/null | awk '{ print $1 }' || :)
      if [ -z "$current_inode" ] || [ "$current_inode" != "$owner_inode" ]; then
        ownerless=1
        owner_inode=$current_inode
      else
        ownerless=$((ownerless + 1))
      fi
      if [ -n "$owner_inode" ] && [ "$ownerless" -ge 3 ]; then stale=1; fi
    fi
    if [ "$stale" -eq 1 ]; then
      if mkdir "$state/mutex.reap" 2>/dev/null; then
        printf '%s\n' "$$" > "$state/mutex.reap/pid"
        if [ -z "$observed" ]; then
          current_inode=$(ls -di "$mutex" 2>/dev/null | awk '{ print $1 }' || :)
          if [ -z "$current_inode" ] || [ "$current_inode" != "$owner_inode" ]; then
            rm -rf "$state/mutex.reap"
            ownerless=0
            continue
          fi
        fi
        read_pid "$mutex/pid"
        if [ "$pid" = "$observed" ] && { [ -z "$pid" ] || ! owner_alive "$pid"; }; then
          rm -rf "$mutex"
          rm -rf "$state/mutex.reap"
          ownerless=0
          reaperless=0
          continue
        fi
        rm -rf "$state/mutex.reap"
      elif [ -d "$state/mutex.reap" ]; then
        read_pid "$state/mutex.reap/pid"
        if [ -n "$pid" ]; then
          reaperless=0
          if ! owner_alive "$pid"; then rm -rf "$state/mutex.reap"; fi
        else
          reaperless=$((reaperless + 1))
          if [ "$reaperless" -ge 3 ]; then rm -rf "$state/mutex.reap"; reaperless=0; fi
        fi
      fi
    fi
    if [ "$attempts" -ge 60 ]; then
      printf 'crystal-upstream: timed out waiting for %s; if its owner is not running, remove that directory and retry.\n' "$mutex" >&2
      exit 1
    fi
    attempts=$((attempts + 1))
    sleep 1
  done
}
acquire
work=$mutex
winwork=$(native_dir "$work")
if [ "$action" = ensure ] && fast_path; then
  printf '%s\n' ok
  exit 0
fi
live_lock=$lock
if [ "$action" != init ] && [ -f "$live_lock" ]; then
  cp -p "$live_lock" "$work/snapshot"
  lock=$work/snapshot
fi

valid_sha() {
  [ "${#1}" -eq 40 ] || return 1
  case $1 in *[!0-9a-f]*) return 1 ;; esac
}

validate_lock() {
  if [ ! -f "$lock" ]; then
    printf '%s\n' 'crystal-upstream: crystal-upstream.lock is missing' >&2
    return 1
  fi
  LC_ALL=C awk '
    function problem(message) { print "crystal-upstream: " message; bad = 1 }
    /^#/ {
      if (body) problem("comments must precede lock entries")
      if ($0 ~ /^# commit([[:space:]]|$)/) {
        commits++
        if ($1 != "#" || $2 != "commit" || NF != 3 || length($3) != 40 || $3 ~ /[^0-9a-f]/)
          problem("invalid commit line")
      }
      next
    }
    {
      body = 1
      tab = index($0, "\t")
      if (!tab) { problem("invalid lock entry: " $0); next }
      head = substr($0, 1, tab - 1)
      path = substr($0, tab + 1)
      n = split(head, field, " ")
      if (n != 3 || (field[1] != "100644" && field[1] != "100755" && field[1] != "120000") ||
          field[2] != "blob" || length(field[3]) != 40 || field[3] ~ /[^0-9a-f]/ ||
          path == "" || index(path, "\t")) {
        problem("invalid lock entry: " $0)
        next
      }
      if (path !~ /^(src|spec)\// || path ~ /^src\/compiler(\/|$)/ ||
          path ~ /(^|\/)\.\.?($|\/)/ || path ~ /\/\// || path ~ /\/$/)
        problem("out-of-scope lock path: " path)
      if (path ~ /[^A-Za-z0-9._\/-]/)
        problem("unsupported lock path: " path)
      if (seen[path]++)
        problem("duplicate lock path: " path)
    }
    END {
      if (commits != 1) problem("lock must have exactly one commit line")
      exit bad
    }
  ' "$lock" >&2 || return 1
  pin=$(awk '$1 == "#" && $2 == "commit" { print $3 }' "$lock")
}

init_cache() {
  valid=0
  if [ -d "$cache" ] && git --git-dir="$cache" rev-parse --git-dir >/dev/null 2>&1; then valid=1; fi
  if [ "$valid" -eq 0 ]; then
    empty=1
    if [ -d "$cache" ]; then
      for entry in "$cache"/* "$cache"/.[!.]* "$cache"/..?*; do
        if [ -e "$entry" ] || [ -L "$entry" ]; then empty=0; break; fi
      done
    elif [ -e "$cache" ] || [ -L "$cache" ]; then
      empty=0
    fi
    if [ "$empty" -eq 0 ]; then
      if [ "$custom_cache" -eq 1 ]; then
        printf 'crystal-upstream: object cache is not a usable git repository: %s\n' "$cache" >&2
        return 1
      fi
      rm -rf "$cache"
    fi
    case $cache in */*) cache_parent=${cache%/*} ;; *) cache_parent=. ;; esac
    mkdir -p "$cache_parent"
    if ! git init -q --bare "$cache" >/dev/null 2>&1; then
      printf 'crystal-upstream: could not initialize object cache: %s\n' "$cache" >&2
      return 1
    fi
  fi
  native_cache=$(native_dir "$cache")
  if [ "$repo" -eq 0 ]; then gitdir=$native_cache; fi
}

set_alternate() {
  alternate=$(native_dir "$1")
  case $alternate in
    *:* | *';'*)
      quoted=$(printf '%s' "$alternate" | sed 's/\\/\\\\/g; s/"/\\"/g')
      alternate=\"$quoted\" ;;
  esac
  case ${MSYSTEM:-}${WINDIR:-} in '') separator=: ;; *) separator=';' ;; esac
  if [ -n "$inherited_alternates" ]; then
    alternates=$inherited_alternates$separator$alternate
  else
    alternates=$alternate
  fi
}

is_promisor() {
  if git --git-dir="$1" config --get extensions.partialclone >/dev/null 2>&1; then return 0; fi
  promisor=$(git --git-dir="$1" config --get-regexp '^remote\..*\.promisor$' 2>/dev/null |
    awk 'tolower($2) == "true" { print "yes"; exit }' || :)
  [ -n "$promisor" ]
}

verify_tree() {
  awk -F '\t' '
    FILENAME == ARGV[1] { expected[$2]=$0; next }
    /^#/ { next }
    expected[$2] != $0 { print "crystal-upstream: lock entry does not match the pin: " $2; bad=1 }
    END { exit bad }
  ' "$work/tree" "$lock" >&2
}

candidate_git() {
  (
    GIT_ALTERNATE_OBJECT_DIRECTORIES=$candidate_alternates
    export GIT_ALTERNATE_OBJECT_DIRECTORIES
    git --git-dir="$candidate_gitdir" "$@"
  )
}

candidate_complete() {
  candidate_gitdir=$1
  candidate_alternates=$2
  candidate_git cat-file -e "$pin^{commit}" 2>/dev/null || return 1
  candidate_git -c core.quotepath=false ls-tree -r "$pin" -- src spec > "$work/tree" 2>/dev/null || return 1
  if ! verify_tree; then return 2; fi
  awk '!/^#/ { print $3 }' "$lock" > "$work/blob-ids"
  candidate_git cat-file --batch-check='%(objecttype)' < "$work/blob-ids" > "$work/blob-types" 2>/dev/null || return 1
  if awk 'FILENAME == ARGV[1] { expected++; next } { count++; if ($0 != "blob") bad=1 } END { exit (bad || count != expected) }' \
    "$work/blob-ids" "$work/blob-types"; then return 0; fi
  return 1
}

objects() {
  if [ "$repo" -eq 0 ]; then init_cache || return 1; fi
  if [ "$repo" -eq 1 ] && ! is_promisor "$gitdir"; then
    if candidate_complete "$gitdir" "$inherited_alternates"; then return 0; else result=$?; fi
    [ "$result" -ne 2 ] || return 1
  fi

  sources=${IYI_CRYSTAL_UPSTREAM_SOURCE:-https://github.com/iyilang/iyi.git https://github.com/crystal-lang/crystal.git}
  if [ -d "$sources" ]; then
    set -- "$sources"
  else
    set -f
    set -- $sources
    set +f
  fi
  for source do
    [ -d "$source" ] || continue
    if source_git=$(git -C "$source" rev-parse --absolute-git-dir 2>/dev/null) && ! is_promisor "$source_git"; then
      if candidate_complete "$source_git" "$inherited_alternates"; then
        source_common=$(git -C "$source" rev-parse --git-common-dir)
        case $source_common in /* | [A-Za-z]:/*) ;; *) source_common=$source/$source_common ;; esac
        set_alternate "$source_common/objects"
        return 0
      else
        result=$?
        [ "$result" -ne 2 ] || return 1
      fi
    fi
  done

  init_cache || return 1
  if ! is_promisor "$native_cache"; then
    if candidate_complete "$native_cache" "$inherited_alternates"; then
      if [ "$repo" -eq 1 ]; then set_alternate "$cache/objects"; fi
      return 0
    else
      result=$?
      [ "$result" -ne 2 ] || return 1
    fi
  fi
  for source do
    case $source in *://* | *:*) ;; *) continue ;; esac
    for delay in 0 2 5; do
      [ "$delay" -eq 0 ] || sleep "$delay"
      if git --git-dir="$native_cache" fetch -q --no-tags --depth=1 -- "$source" "$pin" >/dev/null 2>&1; then
        if candidate_complete "$native_cache" "$inherited_alternates"; then
          if [ "$repo" -eq 1 ]; then set_alternate "$cache/objects"; fi
          return 0
        else
          result=$?
          [ "$result" -ne 2 ] || return 1
        fi
      fi
    done
  done
  count=$(awk '!/^#/ { n++ } END { print n+0 }' "$lock")
  printf 'crystal-upstream: %s files under src/ and spec/ come from Crystal commit %s, and it could not be fetched.\n' "$count" "$pin" >&2
  printf '%s\n' '  Online, run the same command again. Offline, set IYI_CRYSTAL_UPSTREAM_SOURCE to a git repository that has that commit (a clone of iyilang/iyi or crystal-lang/crystal), or IYI_CRYSTAL_UPSTREAM_CACHE to a cache filled while online.' >&2
  return 1
}

lock_paths() { awk -F '\t' '!/^#/ { print $2 }' "$1"; }
lock_entries() { awk '!/^#/ { print }' "$1"; }
refresh() { run_index update-index -q --really-refresh >/dev/null || :; }
edited() { run_index -c core.quotepath=false diff-files --name-only --diff-filter=MT; }
missing() { run_index -c core.quotepath=false diff-files --name-only --diff-filter=D; }
make_index() {
  index=$winwork/new-index
  rm -f "$work/new-index"
  run_index read-tree --empty
  lock_entries "$1" | run_index update-index --index-info
}

show_edits() {
  printf 'crystal-upstream: these files come unchanged from Crystal %s and git does not track them, so an edit to them is in no commit and no CI run sees it:\n' "$pin" >&2
  sed 's/^/  /' "$1" >&2
  printf '%s\n' '  keep an edit:      scripts/crystal-upstream.sh adopt <path>   (iyi tracks the file from then on)' >&2
  printf '%s\n' '  discard the edits: scripts/crystal-upstream.sh restore' >&2
}
refuse() {
  show_edits "$1"
  exit 1
}

block_paths() {
  if [ ! -f "$root/.gitignore" ]; then return 1; fi
  awk '
    { sub(/\r$/, "") }
    $0 == "# BEGIN crystal-upstream" { begin++; if (inside) bad=1; inside=1; next }
    $0 == "# END crystal-upstream" { end++; if (!inside) bad=1; inside=0; next }
    inside { print }
    END { if (begin != 1 || end != 1 || inside || bad) exit 1 }
  ' "$root/.gitignore" > "$1"
}
block_matches() {
  block_paths "$work/block" || return 1
  lock_paths "$lock" | awk '{ print "/" $0 }' > "$work/expected-block"
  cmp -s "$work/block" "$work/expected-block"
}
new_block() {
  lock_paths "$1" | awk '{ print "/" $0 }' > "$work/new-paths"
  awk -v paths="$work/new-paths" '
    { sub(/\r$/, "") }
    $0 == "# BEGIN crystal-upstream" {
      print
      while ((getline path < paths) > 0) print path
      close(paths)
      inside=1
      next
    }
    $0 == "# END crystal-upstream" { inside=0; print; next }
    !inside { print }
  ' "$root/.gitignore" > "$work/new-ignore"
}

if [ "$action" = init ]; then
  if [ -e "$lock" ]; then
    printf '%s\n' 'crystal-upstream: crystal-upstream.lock already exists' >&2
    exit 1
  fi
  valid_sha "$1" || usage
  if [ -f "$root/.gitignore" ] &&
     ! awk '{ sub(/\r$/, "") } $0 == "# BEGIN crystal-upstream" || $0 == "# END crystal-upstream" { found=1 } END { exit found }' "$root/.gitignore"; then
    printf '%s\n' 'crystal-upstream: .gitignore already contains a crystal-upstream marker' >&2
    exit 1
  fi
  if [ -f "$root/.gitignore" ]; then awk '{ print }' "$root/.gitignore" > "$work/new-ignore"; else : > "$work/new-ignore"; fi
  printf '%s\n' '# BEGIN crystal-upstream' '# END crystal-upstream' >> "$work/new-ignore"
  printf '# Files taken unchanged from Crystal.\n# commit %s\n' "$1" > "$work/new-lock"
  mv "$work/new-ignore" "$root/.gitignore"
  mv "$work/new-lock" "$lock"
  exit 0
fi

validate_lock || exit 1

if [ "$action" = adopt ] || [ "$action" = take ]; then
  if ! block_matches; then
    printf '%s\n' 'crystal-upstream: .gitignore block does not match the lock' >&2
    exit 1
  fi
fi

if [ "$action" = adopt ]; then
  printf '%s\n' "$@" > "$work/requested"
  lock_paths "$lock" > "$work/paths"
  for path do
    if ! awk -v path="$path" '$0 == path { found=1 } END { exit !found }' "$work/paths"; then
      printf 'crystal-upstream: path is not in the lock: %s\n' "$path" >&2
      exit 1
    fi
  done
  awk -F '\t' 'FILENAME == ARGV[1] { requested[$0]=1; next } /^#/ || !($2 in requested) { print }' \
    "$work/requested" "$lock" > "$work/new-lock"
  new_block "$work/new-lock"
  if [ -f "$state/index" ] && [ -f "$state/lock" ]; then
    awk -F '\t' '
      FILENAME == ARGV[1] { adopted[$0]=1; next }
      /^#/ || !($2 in adopted) { print }
    ' "$work/requested" "$state/lock" > "$work/adopted-lock"
    rm -f "$state/safe"
    index=$gitstate/index
    while IFS= read -r path; do run_index update-index --force-remove -- "$path"; done < "$work/requested"
    TZ=UTC0 touch -t 197001010000.01 "$state/index" ||
      TZ=UTC0 touch -t 198001020000 "$state/index"
    mv "$work/adopted-lock" "$state/lock"
  fi
  mv "$work/new-ignore" "$root/.gitignore"
  mv "$work/new-lock" "$live_lock"
  for path do printf "%s: now iyi's. git add %s to track it.\n" "$path" "$path"; done
  exit 0
fi

objects || exit 1

if [ "$repo" -eq 1 ]; then
  git -C "$root" -c core.quotepath=false ls-files -s -- src spec > "$work/tracked"
else
  : > "$work/tracked"
fi
awk -F '\t' '{ print $2 }' "$work/tracked" | sort -u > "$work/tracked-paths"
lock_paths "$lock" | sort -u > "$work/locked-paths"
comm -12 "$work/tracked-paths" "$work/locked-paths" > "$work/locked-tracked"
if { [ "$action" = ensure ] || [ "$action" = restore ]; } && [ -s "$work/locked-tracked" ]; then
  printf '%s\n' 'crystal-upstream: these paths are both tracked and in the upstream lock:' >&2
  sed 's/^/  /' "$work/locked-tracked" >&2
  printf '%s\n' '  keep tracking: scripts/crystal-upstream.sh adopt <path>' \
    '  take from the lock: git rm --cached <path>' >&2
  exit 1
fi
if [ "$action" = take ] || [ "$action" = check ]; then
  awk -F '\t' '
    FILENAME == ARGV[1] {
      split($1, entry, " ")
      if (entry[2] == "blob" && $2 !~ /^src\/compiler(\/|$)/) upstream[$2]=entry[1] " " entry[3]
      next
    }
    {
      split($1, entry, " ")
      if (entry[3] == "0" && ($2 in upstream) && upstream[$2] == entry[1] " " entry[2]) print $2
    }
  ' "$work/tree" "$work/tracked" | sort > "$work/identical"
  awk '$0 ~ /[^A-Za-z0-9._\/-]/ { print }' "$work/identical" > "$work/unrepresentable"
  if [ "$action" = take ] && [ -s "$work/unrepresentable" ]; then
    sed 's/^/crystal-upstream: unsupported tracked path: /' "$work/unrepresentable" >&2
    exit 1
  fi
fi
if [ "$action" = take ]; then
  if [ "$repo" -ne 1 ]; then
    printf '%s\n' 'crystal-upstream: take requires a git worktree' >&2
    exit 1
  fi
  cp "$gitdir/index" "$work/tracked-index"
  index=$winwork/tracked-index
  TZ=UTC0 touch -t 197001010000.01 "$work/tracked-index" ||
    TZ=UTC0 touch -t 198001020000 "$work/tracked-index"
  run_index -c core.quotepath=false diff-files --name-only -- src spec | sort > "$work/modified"
  comm -23 "$work/identical" "$work/modified" > "$work/eligible"
  if [ "$1" = --all ]; then
    cp "$work/eligible" "$work/requested"
  else
    printf '%s\n' "$@" | LC_ALL=C sort -u > "$work/requested"
    comm -23 "$work/requested" "$work/eligible" > "$work/refused"
    if [ -s "$work/refused" ]; then
      sed 's/^/crystal-upstream: not an unchanged tracked in-scope file: /' "$work/refused" >&2
      exit 1
    fi
  fi
  awk '/^#/ { print }' "$lock" > "$work/new-lock"
  {
    lock_entries "$lock"
    awk -F '\t' 'FILENAME == ARGV[1] { requested[$0]=1; next } $2 in requested { print }' "$work/requested" "$work/tree"
  } | LC_ALL=C sort -t "$(printf '\t')" -k2 >> "$work/new-lock"
  new_block "$work/new-lock"
  if [ -s "$work/requested" ]; then
    git --literal-pathspecs -C "$root" rm -q --cached --pathspec-from-file="$work/requested" >/dev/null
  fi
  mv "$work/new-ignore" "$root/.gitignore"
  mv "$work/new-lock" "$live_lock"
  count=$(awk 'END { print NR+0 }' "$work/requested")
  printf 'took %s files\n' "$count"
  exit 0
fi

if [ "$action" = check ]; then
  problems=0
  lock_paths "$lock" > "$work/paths"
  LC_ALL=C sort "$work/paths" > "$work/sorted"
  if ! cmp -s "$work/paths" "$work/sorted"; then
    printf '%s\n' 'crystal-upstream: lock paths are not sorted' >&2
    problems=1
  fi
  if ! awk 'seen[$0]++ { print "crystal-upstream: duplicate lock path: " $0; bad=1 } END { exit bad }' "$work/sorted" >&2; then problems=1; fi
  lock_entries "$lock" > "$work/entries"
  if ! awk -F '\t' '
    FILENAME == ARGV[1] { expected[$2]=$0; next }
    expected[$2] != $0 { print "crystal-upstream: lock entry does not match the pin: " $2; bad=1 }
    END { exit bad }
  ' "$work/tree" "$work/entries" >&2; then problems=1; fi
  awk -F '\t' '{ print $2 }' "$work/tracked" | LC_ALL=C sort -u > "$work/tracked-paths"
  LC_ALL=C sort -u "$work/paths" > "$work/unique-paths"
  comm -12 "$work/tracked-paths" "$work/unique-paths" > "$work/locked-tracked"
  if [ -s "$work/locked-tracked" ]; then
    sed 's/^/crystal-upstream: lock path is tracked: /' "$work/locked-tracked" >&2
    problems=1
  fi
  if ! block_matches; then
    printf '%s\n' 'crystal-upstream: .gitignore block does not match the lock' >&2
    problems=1
  fi
  if [ -s "$work/identical" ]; then
    sed 's/^/crystal-upstream: tracked file matches the pin, run take: /' "$work/identical" >&2
    problems=1
  fi
  [ "$problems" -eq 0 ] || exit 1
  printf '%s\n' ok
  exit 0
fi

guard_paths() {
  while IFS= read -r path; do
    parent=${path%/*}
    prefix=
    while [ -n "$parent" ]; do
      case $parent in
        */*) part=${parent%%/*}; parent=${parent#*/} ;;
        *) part=$parent; parent= ;;
      esac
      if [ -n "$prefix" ]; then prefix=$prefix/$part; else prefix=$part; fi
      if [ -L "$prefix" ] || { [ -e "$prefix" ] && [ ! -d "$prefix" ]; }; then
        printf 'crystal-upstream: unsafe parent of %s: %s\n' "$path" "$prefix" >&2
        return 1
      fi
    done
    if [ -d "$path" ] && [ ! -L "$path" ]; then
      printf 'crystal-upstream: refusing to replace directory: %s\n' "$path" >&2
      return 1
    fi
  done < "$1"
}

publish_state() {
  stamp=$1
  cp "$stamp" "$work/stamp"
  TZ=UTC0 touch -t 197001010000.01 "$work/new-index" ||
    TZ=UTC0 touch -t 198001020000 "$work/new-index"
  rm -f "$state/safe" "$state/lock"
  mv "$work/new-index" "$state/index"
  mv "$work/stamp" "$state/lock"
  : > "$state/safe"
}

if [ "$action" = restore ]; then
  lock_paths "$lock" > "$work/paths"
  if [ "$#" -eq 0 ]; then
    cp "$work/paths" "$work/requested"
  else
    printf '%s\n' "$@" | LC_ALL=C sort -u > "$work/requested"
    LC_ALL=C sort -u "$work/paths" > "$work/unique-paths"
    comm -23 "$work/requested" "$work/unique-paths" > "$work/refused"
    if [ -s "$work/refused" ]; then
      sed 's/^/crystal-upstream: path is not in the lock: /' "$work/refused" >&2
      exit 1
    fi
  fi
  guard_paths "$work/requested"
  if [ -f "$state/index" ] && [ -f "$state/lock" ]; then
    cp "$state/lock" "$work/prior-lock"
    rm -f "$state/safe" "$state/lock"
  fi
  make_index "$lock"
  if [ -s "$work/requested" ]; then
    run_index checkout-index -f -u --stdin < "$work/requested"
  fi
  # Preserve the old baseline for paths not restored when the lock changed.
  if [ -f "$state/index" ] && [ -f "$work/prior-lock" ]; then
    awk -F '\t' '
      FILENAME == ARGV[1] { requested[$0]=1; next }
      FILENAME == ARGV[2] { if ($0 !~ /^#/ && $2 in requested) replacement[$2]=$0; next }
      /^#/ { print; next }
      $2 in replacement { print replacement[$2]; next }
      { print }
    ' "$work/requested" "$lock" "$work/prior-lock" > "$work/restored-lock"
    awk -F '\t' '
      FILENAME == ARGV[1] { present[$2]=1; next }
      FILENAME == ARGV[2] { requested[$0]=1; next }
      $0 !~ /^#/ && ($2 in requested) && !($2 in present) { print }
    ' "$work/prior-lock" "$work/requested" "$lock" >> "$work/restored-lock"
    make_index "$work/restored-lock"
    refresh
    publish_state "$work/restored-lock"
  fi
  printf '%s\n' ok
  exit 0
fi

# Keep the prior index until every edit has been classified.
: > "$work/old-edits"
: > "$work/old-paths"
: > "$work/old-missing"
if [ -f "$state/index" ] && [ -f "$state/lock" ]; then
  cp "$state/index" "$work/old-index"
  index=$winwork/old-index
  TZ=UTC0 touch -t 197001010000.01 "$work/old-index" ||
    TZ=UTC0 touch -t 198001020000 "$work/old-index"
  refresh
  edited > "$work/old-edits"
  missing > "$work/old-missing"
  lock_paths "$state/lock" > "$work/old-paths"
fi
make_index "$lock"
refresh
edited > "$work/new-edits"
lock_entries "$lock" > "$work/new-entries"
if [ -f "$state/lock" ] && [ -f "$state/index" ]; then
  lock_entries "$state/lock" > "$work/old-entries"
else
  : > "$work/old-entries"
fi
awk -F '\t' '
  FILENAME == ARGV[1] { old[$2]=$0; next }
  ($2 in old) && old[$2] != $0 { print $2 }
' "$work/old-entries" "$work/new-entries" > "$work/changed"
awk '
  FILENAME == ARGV[1] { changed[$0]=1; next }
  FILENAME == ARGV[2] || FILENAME == ARGV[3] { edited[$0]=1; next }
  ($0 in changed) && !($0 in edited) { print }
' "$work/changed" "$work/old-edits" "$work/old-missing" "$work/new-edits" > "$work/force"
LC_ALL=C sort "$work/new-edits" > "$work/new-edits-sorted"
LC_ALL=C sort "$work/force" > "$work/force-sorted"
comm -23 "$work/new-edits-sorted" "$work/force-sorted" > "$work/user-edits"
sort -u "$work/old-paths" > "$work/old-paths-sorted"
comm -23 "$work/old-paths-sorted" "$work/locked-paths" > "$work/retired-all"
comm -23 "$work/retired-all" "$work/tracked-paths" > "$work/retired"
sort -u "$work/old-edits" > "$work/old-edits-sorted"
sort -u "$work/old-missing" > "$work/old-missing-sorted"
comm -12 "$work/retired" "$work/old-edits-sorted" > "$work/retired-edits"
comm -23 "$work/retired" "$work/old-edits-sorted" > "$work/retired-unmodified"
comm -23 "$work/retired-unmodified" "$work/old-missing-sorted" > "$work/retired-remove"
if [ -s "$work/retired-edits" ]; then
  printf '%s\n' 'crystal-upstream: these retired upstream files have local edits and cannot be removed:' >&2
  sed 's/^/  /' "$work/retired-edits" >&2
  printf '%s\n' '  keep an edit: git add <path>' '  discard the edit: remove the file' >&2
  exit 1
fi
if [ -s "$work/user-edits" ]; then
  if [ "${IYI_CRYSTAL_UPSTREAM_EDITS:-}" = keep ]; then
    printf '%s\n' 'crystal-upstream: warning: keeping edits to untracked upstream files' >&2
    show_edits "$work/user-edits"
  else
    refuse "$work/user-edits"
  fi
fi
guard_paths "$work/force"
guard_paths "$work/retired-remove"
if [ -s "$work/retired-remove" ] || [ -s "$work/force" ]; then
  rm -f "$state/safe" "$state/lock"
fi
while IFS= read -r path; do
  rm -f "$path"
  parent=${path%/*}
  while [ "$parent" != src ] && [ "$parent" != spec ]; do
    rmdir "$parent" 2>/dev/null || break
    parent=${parent%/*}
  done
done < "$work/retired-remove"
if [ -s "$work/force" ]; then
  run_index checkout-index -f -u --stdin < "$work/force"
fi
missing > "$work/missing"
guard_paths "$work/missing"
if [ -s "$work/missing" ]; then
  run_index checkout-index -q -u --stdin < "$work/missing"
  while IFS= read -r path; do touch -h -r "$lock" "$path"; done < "$work/missing"
fi
refresh
missing > "$work/still-missing"
if [ -s "$work/still-missing" ]; then
  printf '%s\n' 'crystal-upstream: could not write every file the lock lists' >&2
  exit 1
fi
publish_state "$lock"
printf '%s\n' ok

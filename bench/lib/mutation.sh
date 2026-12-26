#!/usr/bin/env bash
# Shared mutation proof for the selfhost gates (SPEC 3.8).
#
#   . "$REPO/bench/lib/mutation.sh"
#   prove_mutation     <label> <file> <old> <new> -- <check command...>
#   prove_mutation_all <label> <file> <old> <new> -- <check command...>
#
# Copies <file> aside, replaces <old> with <new> (literal text, not a pattern),
# then runs the check and requires a controlled failure.
#   prove_mutation     replaces the FIRST occurrence of <old>.
#   prove_mutation_all replaces EVERY occurrence, as sed's s/// does on each
#                      matching line. Use it where the mutation is meant to
#                      change every site the label names.
#   - check exits 1 -> prints "    caught: <label>", returns 0 (after "    slow: <seconds> s: <label>" when the
#     check took a minute or more)
#   - any other status -> prints "    FAIL: ...", returns 1
#   - <old> absent, or the patch changes nothing -> prints
#     "PATCH CHANGED NOTHING: this proves nothing", exits 3
#   - MUTATION_SKIP=1 in the environment -> no file is touched, prints
#     "    NOT RUN (MUTATION_SKIP=1, ...): <label>", returns 1. A gate run that
#     way shows its fixtures quickly and always ends red.
#   - MUTATION_PART=K/N in the environment -> only the proofs whose label the
#     checksum deals to part K of N are made; the others print
#     "    part K/N leaves: <label>" and return 0, with no file touched.
#     MUTATION_LANE=K/N, with or without a part, takes the Kth of N lanes of the proofs by label alone (scripts/gate_lanes.sh
#     runs the N lanes at once, each in a checkout of its own); one lane by itself is a sample of the gate.
#     mutation_leaves <label> answers it for a gate that does work before a
#     proof (a clean baseline) and would skip that too.
#     MUTATION_DEAL, a list of part numbers, deals by the checksum modulo its length instead of modulo N: a gate
#     whose parts took unequal seconds moves some of its checksums from a slower part to a faster one.
#     The part of a proof is a function of its label alone, never of the order
#     the gate reaches it or of what ran before, so the N parts of one gate
#     make every proof once between them whatever each part's other checks
#     meet. A gate split this way is one script run N times, once per part.
#
# The check runs as a background job in its own process group. The file is
# restored, and the copy aside removed, through traps on EXIT, INT and TERM,
# so an interrupt never leaves a mutated source behind. The copy aside, the
# mutated text and the restored text are written with read and write alone and
# read back before the proof goes on (mutation_copy): a copy that lost data
# without an error would leave every proof after it a source with a hole, and
# does not go unseen. The traps that were
# set before the call (for example a WORK cleanup) are put back afterwards.
#
# The check has MUTATION_LIMIT seconds (default 1800): a mutant that makes the compiler loop would otherwise run until the CI
# job's own limit, or for a day on a box nobody watches. Past it the check's whole process tree is killed (bench/lib/limits.sh:
# the group and its descendants, `taskkill /T` on Windows), the line "    FAIL: mutation check did not end within N s: <label>"
# is printed with the command line and CPU seconds of each process still running, and the proof returns 1 as a failure, never as
# "caught"; the gate goes on with the next proof. A check still running after GATE_HEARTBEAT seconds (default 300) says so.
#
# The check is a command or a shell function. It must return 1 only when
# the mutated behavior is detected. Build failures and crashes are invalid;
# checks handle those explicitly, and other check-process statuses fail here.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/limits.sh" || exit 1

_PM_ARMED=0
_PM_FILE=""
_PM_BACKUP=""
_PM_CHILD=""
_PM_MONITOR=0
_PM_RESTORE_FAILED=0
_PM_SAVED_EXIT=""
_PM_SAVED_INT=""
_PM_SAVED_TERM=""

_prove_mutation_restore() {
  if [ -n "$_PM_CHILD" ]; then
    if [ "$_PM_MONITOR" -eq 1 ]; then
      kill -TERM -- "-$_PM_CHILD" 2>/dev/null || true
    else
      kill -TERM "$_PM_CHILD" 2>/dev/null || true
    fi
    wait "$_PM_CHILD" 2>/dev/null || true
    _PM_CHILD=""
  fi
  if [ -n "$_PM_BACKUP" ] && [ -f "$_PM_BACKUP" ]; then
    if mutation_copy "$_PM_BACKUP" "$_PM_FILE"; then
      rm -f "$_PM_BACKUP"
    else
      echo "prove_mutation: $_PM_FILE could not be put back as it was; the original is in $_PM_BACKUP" >&2
      _PM_RESTORE_FAILED=1
    fi
  fi
  _PM_BACKUP=""
}

_prove_mutation_disarm() {
  [ "$_PM_ARMED" -eq 1 ] || return 0
  _prove_mutation_restore
  if [ "$_PM_RESTORE_FAILED" -eq 1 ]; then
    echo "prove_mutation: a mutated source may be left in the checkout: stopping" >&2
    exit 2
  fi
  trap - EXIT INT TERM
  [ -n "$_PM_SAVED_EXIT" ] && eval "$_PM_SAVED_EXIT"
  [ -n "$_PM_SAVED_INT" ] && eval "$_PM_SAVED_INT"
  [ -n "$_PM_SAVED_TERM" ] && eval "$_PM_SAVED_TERM"
  _PM_ARMED=0
}

_prove_mutation_signal() {
  _prove_mutation_disarm
  exit "$1"
}

_prove_mutation_arm() {
  _PM_FILE="$1"
  _PM_BACKUP="$2"
  _PM_SAVED_EXIT="$(trap -p EXIT)"
  _PM_SAVED_INT="$(trap -p INT)"
  _PM_SAVED_TERM="$(trap -p TERM)"
  _PM_ARMED=1
  trap '_prove_mutation_restore' EXIT
  trap '_prove_mutation_signal 130' INT
  trap '_prove_mutation_signal 143' TERM
}

# mutation_leaves <label>: 0 when MUTATION_PART is set and deals <label> to another part, 1 otherwise.
mutation_leaves() {
  # MUTATION_MATCH='<ERE>': only the proofs whose label matches it (grep -E), to run one proof or a few by themselves.
  if [ -n "${MUTATION_MATCH:-}" ] && ! printf '%s\n' "$1" | grep -Eq -- "$MUTATION_MATCH"; then
    MUTATION_LEFT_BY="match"
    return 0
  fi
  # MUTATION_LANE=K/N (scripts/gate_lanes.sh): lane K of N takes the proofs whose label's checksum, divided by 1000, is K-1
  # modulo N, whichever part is run. The N lanes make every proof of the part once between them, as the parts do.
  if [ -n "${MUTATION_LANE:-}" ]; then
    local lk="${MUTATION_LANE%/*}" ln="${MUTATION_LANE#*/}" ld
    case "$lk$ln" in "" | *[!0-9]*) echo "mutation_leaves: MUTATION_LANE=$MUTATION_LANE: want K/N" >&2; exit 2 ;; esac
    if [ "$lk" -lt 1 ] || [ "$lk" -gt "$ln" ] || [ "$MUTATION_LANE" != "$lk/$ln" ]; then
      echo "mutation_leaves: MUTATION_LANE=$MUTATION_LANE: want K/N with K from 1 to N" >&2
      exit 2
    fi
    ld="$(printf '%s' "$1" | cksum)"
    ld="${ld%% *}"
    [ $((ld / 1000 % ln + 1)) -eq "$lk" ] || { MUTATION_LEFT_BY="lane $MUTATION_LANE"; return 0; }
  fi
  [ -n "${MUTATION_PART:-}" ] || return 1
  local part="${MUTATION_PART%/*}" parts="${MUTATION_PART#*/}" dealt
  case "$part$parts" in "" | *[!0-9]*) echo "mutation_leaves: MUTATION_PART=$MUTATION_PART: want K/N, such as 2/3" >&2; exit 2 ;; esac
  if [ "$part" -lt 1 ] || [ "$part" -gt "$parts" ] || [ "$MUTATION_PART" != "$part/$parts" ]; then
    echo "mutation_leaves: MUTATION_PART=$MUTATION_PART: want K/N with K from 1 to N" >&2
    exit 2
  fi
  dealt="$(printf '%s' "$1" | cksum)"
  dealt="${dealt%% *}"
  if [ -n "${MUTATION_DEAL:-}" ]; then
    # MUTATION_DEAL lists, for each value of the label's checksum modulo the list's length, the part that holds it.
    local deal=($MUTATION_DEAL)
    [ "${deal[$((dealt % ${#deal[@]}))]}" -ne "$part" ] && { MUTATION_LEFT_BY="part $MUTATION_PART"; return 0; }
  else
    [ $((dealt % parts + 1)) -ne "$part" ] && { MUTATION_LEFT_BY="part $MUTATION_PART"; return 0; }
  fi
  return 1
}

# mutation_copy <src> <dst>: <dst> holds <src>'s bytes, read back before it returns 0 (1 after three tries). The bytes
# go through read and write, never through cp: a darwin runner (2026-12-20, bodies_1b) was left a source whose tail
# from a 16 KiB boundary on was zeros, with no error from the cp that restored it, and every proof after it was
# invalid. Read back, a copy that lost data is made again, or stops the gate where it happened.
mutation_copy() {
  local src="$1" dst="$2" try=0
  while [ "$try" -lt 3 ]; do
    if cat "$src" > "$dst" && cmp -s "$src" "$dst"; then return 0; fi
    try=$((try + 1))
    sleep 1
  done
  return 1
}

# mutation_tree_digest <dir>...: one line, the digest of the names and bytes of every file under the directories. A gate
# that keeps the executable it built from clean sources aside takes it when the sources are made, and again when a proof
# has put them back: the executable is the clean build's only when the two lines are the same.
mutation_tree_digest() {
  local sum
  if command -v sha1sum > /dev/null 2>&1; then sum="sha1sum"; elif command -v shasum > /dev/null 2>&1; then sum="shasum -a 1"; else sum="cksum"; fi
  find "$@" -type f -print0 | xargs -0 $sum | LC_ALL=C sort | $sum | awk '{ print $1 }'
}

# mutation_with_line <file> <old> <new> <command...>: runs <command> with <file> as it is but for its lines that are
# exactly <old>, which read <new>; <file> is put back as it was found, and the status is the command's (2 when the
# edit or the putting back could not be made, or no line is <old>). For a check that switches one rule off in the
# mutated copy of the file before it builds: called in a clean baseline it leaves the file as it was found as well.
# The edit is perl's, on bytes and with no pattern: awk's -v reads backslash escapes in <old>, and darwin's awk
# keeps no NUL.
mutation_with_line() {
  local file="$1" old="$2" new="$3" keep edited rc=0 edit_rc=0
  shift 3
  keep="$(mktemp)" || return 2
  edited="$(mktemp)" || { rm -f "$keep"; return 2; }
  mutation_copy "$file" "$keep" || { rm -f "$keep" "$edited"; return 2; }
  MUT_OLD="$old" MUT_NEW="$new" perl -e '
    local $/; binmode STDIN; binmode STDOUT;
    my @lines = split(/\n/, <STDIN>, -1); my $n = 0;
    for (@lines) { if ($_ eq $ENV{MUT_OLD}) { $_ = $ENV{MUT_NEW}; $n++ } }
    exit 4 if $n == 0;
    print join("\n", @lines);
  ' < "$keep" > "$edited" || edit_rc=$?
  if [ "$edit_rc" -ne 0 ]; then
    rm -f "$keep" "$edited"
    echo "mutation_with_line: no line of $file is exactly: $old" >&2
    return 2
  fi
  if ! mutation_copy "$edited" "$file"; then
    mutation_copy "$keep" "$file"
    rm -f "$keep" "$edited"
    return 2
  fi
  "$@" || rc=$?
  mutation_copy "$keep" "$file" || rc=2
  rm -f "$keep" "$edited"
  return "$rc"
}

# _prove_mutation_run <all|first> <label> <file> <old> <new> -- <check...>
_prove_mutation_run() {
  local mode="$1" label="$2" file="$3" old="$4" new="$5"
  shift 5
  if [ "${1:-}" != "--" ]; then
    echo "prove_mutation: expected -- before the check command ($label)" >&2
    exit 2
  fi
  shift
  if [ "$#" -eq 0 ]; then
    echo "prove_mutation: no check command given ($label)" >&2
    exit 2
  fi

  if mutation_leaves "$label"; then
    echo "    $MUTATION_LEFT_BY leaves: $label"
    return 0
  fi
  if [ -n "${MUTATION_ONLY:-}" ] && ! [[ "$label" =~ $MUTATION_ONLY ]]; then
    echo "    only leaves: $label"
    return 0
  fi

  # MUTATION_SKIP=1 is for a quick look at a gate's fixtures while working: no mutation is applied, and each proof
  # answers as NOT caught, so the gate ends red by its own count and a quick run can never be read as a pass.
  if [ "${MUTATION_SKIP:-0}" = 1 ]; then
    echo "    NOT RUN (MUTATION_SKIP=1, so this gate cannot pass): $label"
    return 1
  fi

  # The edit is made by perl, on bytes, with index and substr: literal text, never a pattern. It was a bash
  # substitution on the whole file held in a variable, which had two defects under bash 3.2 (darwin's /bin/bash, the
  # bash of a macos runner). A quoted replacement kept its quotes as text, so every mutation arrived wrapped in '"'
  # and a patch that changes nothing changed two bytes and ran as a mutation. And the substitution is quadratic
  # there: 2.4 seconds on a 5 KB file, more than a minute on an 82 KB one, about three quarters of an hour on the
  # parser, per mutation; the darwin gates never finished.
  local patched backup log rc=0 monitor_was_on=0 edit_rc=0 started
  patched="$(mktemp)"
  backup="$(mktemp)"
  # The copy aside is perl's too, the bytes it read: the file it is the copy of is the one the patch was made from.
  MUT_OLD="$old" MUT_NEW="$new" MUT_MODE="$mode" MUT_BACKUP="$backup" perl -e '
    local $/; binmode STDIN; binmode STDOUT;
    my $s = <STDIN>; my $old = $ENV{MUT_OLD}; my $new = $ENV{MUT_NEW};
    exit 4 if length($old) == 0 || index($s, $old) < 0;
    open(my $aside, ">:raw", $ENV{MUT_BACKUP}) or exit 6;
    print $aside $s; close($aside) or exit 6;
    my ($out, $pos, $i) = ("", 0, 0);
    while (($i = index($s, $old, $pos)) >= 0) {
      $out .= substr($s, $pos, $i - $pos) . $new;
      $pos = $i + length($old);
      last unless $ENV{MUT_MODE} eq "all";
    }
    print $out . substr($s, $pos);
  ' < "$file" > "$patched" || edit_rc=$?
  if [ "$edit_rc" -eq 4 ]; then
    rm -f "$patched" "$backup"
    echo "PATCH CHANGED NOTHING: this proves nothing ($label: text not found in $file)"
    exit 3
  fi
  if [ "$edit_rc" -ne 0 ]; then
    rm -f "$patched" "$backup"
    echo "prove_mutation: the edit of $file could not be made ($label: perl exit $edit_rc)" >&2
    exit 2
  fi
  if cmp -s "$file" "$patched"; then
    rm -f "$patched" "$backup"
    echo "PATCH CHANGED NOTHING: this proves nothing ($label: replacement left $file unchanged)"
    exit 3
  fi
  if ! cmp -s "$file" "$backup"; then
    rm -f "$patched" "$backup"
    echo "prove_mutation: $file is not what was read from it, so it cannot be put back ($label)" >&2
    exit 2
  fi
  log="$(mktemp)"

  case $- in *m*) monitor_was_on=1 ;; esac
  set -m
  _PM_MONITOR=1
  _prove_mutation_arm "$file" "$backup"
  if ! mutation_copy "$patched" "$file"; then
    rm -f "$patched" "$log"
    echo "prove_mutation: the mutated text could not be written to $file ($label)" >&2
    _prove_mutation_disarm
    exit 2
  fi
  rm -f "$patched"

  started=$SECONDS
  { "$@" > "$log" 2>&1 < /dev/null & } 2>/dev/null
  _PM_CHILD=$!
  local timed_out=0
  _gl_wait "$_PM_CHILD" "${MUTATION_LIMIT:-1800}" "$label" "mutation check" || rc=$?
  timed_out=$_GL_TIMED_OUT
  _PM_CHILD=""
  # A proof that took a minute or more says so, with its seconds: how the proofs of a gate are dealt to its parts
  # (MUTATION_PART) is by label alone, so the seconds are what shows a part a slow proof made heavy.
  [ $((SECONDS - started)) -lt 60 ] || echo "    slow: $((SECONDS - started)) s: $label"

  _prove_mutation_disarm
  [ "$monitor_was_on" -eq 1 ] || set +m
  _PM_MONITOR=0

  if [ "$timed_out" -eq 1 ]; then
    echo "    check output (last lines):"
    tail -n 15 "$log" | sed 's/^/      /'
    rm -f "$log"
    return 1
  fi
  if [ "$rc" -eq 1 ]; then
    echo "    caught: $label"
    awk '/^decisive: / { print "      " $0; exit }' "$log"
    rm -f "$log"
    return 0
  fi
  if [ "$rc" -eq 0 ]; then
    echo "    FAIL: mutation was not caught: $label"
  else
    echo "    FAIL: mutation check exited $rc instead of 0 or 1: $label"
  fi
  echo "    check exit: $rc"
  echo "    check output:"
  sed 's/^/      /' "$log"
  rm -f "$log"
  return 1
}

prove_mutation() {
  _prove_mutation_run first "$@"
}

prove_mutation_all() {
  _prove_mutation_run all "$@"
}

# A panic identifies a compiler refusal only when its source site is known.
# Library panics omit that site; signals and other raises never count.
refusal_site() {
  awk '/^  at .*:[0-9]+$/ {
    site = substr($0, 6); gsub(/\\/, "/", site)
    i = index(site, "src/compiler/")
    if (i == 1 || (i > 1 && substr(site, i - 1, 1) == "/")) print substr(site, i)
    exit
  }' "$1"
}

refusal_note() {
  local site
  site="$(refusal_site "$2")"
  printf 'exit %s: %s%s' "$1" "$(awk 'NR == 1 { print; exit }' "$2")" "${site:+ (at $site)}"
}

# port_refusal <status> <stderr-file>
# Match refuse_port or MainVisitor's refusal raises in the source used to
# build this mutant. An index, cast, BUG or driver panic is not a refusal.
port_refusal() {
  local first site text
  [ "$1" -eq 1 ] || return 1
  first="$(awk 'NR == 1 { print; exit }' "$2")"
  case "$first" in
    "Error: "*) return 0 ;;
    "iyi: panic: "*) ;;
    *) return 1 ;;
  esac
  site="$(refusal_site "$2")"
  case "$site" in
    src/compiler/semantic/main_visitor.iyi:*) ;;
    *) return 1 ;;
  esac
  text="$(awk -v n="${site##*:}" 'NR == n { sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); print; exit }' "$REPO/${site%:*}")"
  # Raised where it is met, kept from a pass until the types settle, met in the typing thrown away, or a probe's.
  case "$text" in
    'raise(message) unless LateInstances.defer?' | 'raise(kept.reason)' | 'raise(reason)' | 'raise(collect.messages[0])') return 0 ;;
    *) return 1 ;;
  esac
}

# expected_refusal <status> <stderr-file> <source-file|refuse_port> <message-ERE>
# A proof may name another refusal path and its expected diagnostic. The message
# reaches grep as a here-string, not through a pipe. body_mutation_check in
# bench/lib/selfhost_bodies.sh reads the last command of a check's trace as its
# assertion, and a pipe's two commands trace in either order: with printf last,
# a proof that was caught read as invalid (job 141843929091 of jwaldrip/iyi,
# with two gates at a time).
expected_refusal() {
  local first message site
  [ "$1" -eq 1 ] || return 1
  # A refusal deferred for a late-instance retry (LateInstances) never raises in the bodies task, so no
  # `iyi: panic:` line is printed; the refusal that stands is printed by the tool as `bodies: <message>`
  # (the same form bodies_1's call_refusal_at_expected accepts). It carries no panic site: the message
  # pattern is the whole check.
  message="$(grep '^iyi-compile-native: bodies: ' "$2" | head -n 1)"
  if [ -n "$message" ]; then
    message="${message#iyi-compile-native: bodies: }"
    grep -Eq -- "$4" <<< "$message" && return 0
    return 1
  fi
  first="$(awk 'NR == 1 { print; exit }' "$2")"
  if [ "$3" = refuse_port ]; then
    case "$first" in "Error: "*) message="${first#Error: }" ;; *) return 1 ;; esac
  else
    case "$first" in "iyi: panic: "*) message="${first#iyi: panic: }" ;; *) return 1 ;; esac
    site="$(refusal_site "$2")"
    [ "${site%:*}" = "$3" ] || return 1
  fi
  grep -Eq -- "$4" <<< "$message"
}

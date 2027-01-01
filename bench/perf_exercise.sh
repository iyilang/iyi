#!/usr/bin/env bash
# `iyi perf` (tools/iyi-perf), and the way `iyi NAME` finds its `iyi-NAME`.
#
#     bash bench/perf_exercise.sh
#
#   * `iyi NAME` looked for `iyi-NAME` on PATH alone, so `./bin/iyi perf`, and
#     the compiler run by its path out of an unpacked archive, said "unknown
#     command" about a helper in the compiler's own directory.
#   * A panic writes the allocation report on its way out. A report path that
#     could not be opened panicked in the writing, which wrote the report,
#     which panicked.
#   * A `perf` that counts nothing still exits 0, and a hybrid CPU writes one
#     line per kind of core. Both are fed to the tool by a `perf` of this
#     script's own, on Linux, where the tool asks `perf`.
#
# Exits non-zero if any case fails.

set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/end_process.sh"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
exe=
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    REPO="$(cygpath -m "$REPO")"
    WORK="$(cygpath -m "$WORK")"
    exe=.exe
    ;;
esac
trap 'rm -rf "$WORK"' EXIT
status=0

fail() {
  echo "  $1"
  [ -z "${2:-}" ] || sed -n '1,8p' "$2"
  status=1
}

# The compiler itself, which the lookup cases copy: `bin/iyi` is a script
# that finds its binary from where it is.
compiler="$IYI"
[ "$(head -c 2 "$IYI")" != "#!" ] || compiler="$REPO/.build/iyi$exe"

mkdir -p "$WORK/beside" "$WORK/link" "$WORK/tmp"
cd "$WORK" || exit 1
printf 'module main\n\nputs "beside: " + Program.args.join(" ")\n' > extension.iyi
printf 'module main\n\nputs "hello"\n' > hello.iyi
printf 'module main\n\nraise "the panic of this program"\n' > panics.iyi
"$IYI" build -o "$WORK/beside/iyi-beside$exe" extension.iyi || exit 1
"$IYI" build -o "$WORK/beside/iyi-perf$exe" "$REPO/tools/iyi-perf/perf.iyi" || exit 1
cp "$compiler" "$WORK/beside/iyi$exe"

echo "== the helper beside the compiler, with PATH naming neither"
# On Windows the compiler's DLLs are found on PATH, which names neither directory as it stands.
path=/usr/bin:/bin
[ -z "$exe" ] || path="$PATH"
found() { # found <label> <compiler>
  local out
  out="$(env -u IYI_EXEC_PATH -u CRYSTAL_EXEC_PATH PATH="$path" "$2" beside one two 2>&1)"
  if [ "${out%$'\r'}" = "beside: one two" ]; then
    echo "  $1: iyi-beside ran, with the line's rest"
  else
    fail "$1: expected iyi-beside to run, got: $out"
  fi
}
found "the compiler by its path" "$WORK/beside/iyi$exe"
if [ -z "$exe" ]; then
  ln -s "$WORK/beside/iyi" "$WORK/link/iyi"
  found "the compiler by a symlink elsewhere" "$WORK/link/iyi"
fi

# `iyi perf` out of that directory: the copied compiler is told where this
# checkout's library is.
perf() { # perf <args...>
  env -u IYI_EXEC_PATH -u CRYSTAL_EXEC_PATH IYI_PATH="$REPO/src" TMPDIR="$WORK/tmp" "$WORK/beside/iyi$exe" perf "$@"
}

echo "== iyi perf, saved and compared"
if perf hello.iyi --runs 1 --save base.json > out 2>&1 && perf hello.iyi --runs 1 --compare base.json > out 2>&1; then
  echo "  a program compares clean against its own baseline"
else
  fail "save and compare did not succeed:" out
fi
left="$(ls "$WORK/tmp" | grep '^iyi-perf')"
if [ -z "$left" ]; then
  echo "  nothing of the runs is left in the temporary directory"
else
  fail "left in the temporary directory: $left"
fi
for limit in Infinity NaN -1; do
  if perf hello.iyi --compare base.json --max-instructions "$limit" > out 2>&1; then
    fail "--max-instructions $limit was accepted"
  elif grep -q "takes a percentage" out; then
    echo "  --max-instructions $limit is refused"
  else
    fail "--max-instructions $limit failed for another reason:" out
  fi
done

echo "== an allocation report that cannot be written"
"$IYI" build -Diyi_count_allocs -o "$WORK/panics$exe" panics.iyi || exit 1
"$IYI" build -Diyi_count_allocs -o "$WORK/counted$exe" hello.iyi || exit 1
# A program that loops is ended after a minute and fails the case.
ends() { # ends <status> <panic lines> <label> <report path> <program>
  IYI_ALLOC_REPORT="$4" "$5" > out 2>&1 &
  local pid=$! waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 600 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    end_process "$pid" KILL
    wait "$pid" 2>/dev/null
    fail "$3: still running after a minute"
    return
  fi
  wait "$pid"
  local code=$? said
  said="$(grep -c '^iyi: panic:' out)"
  if [ "$code" -eq "$1" ] && [ "$said" -eq "$2" ]; then
    echo "  $3: exits $code, $said panic line(s)"
  else
    fail "$3: exit $code with $said panic line(s), expected $1 with $2:" out
  fi
}
for at in "" "$WORK/no/such/directory/report" "$WORK/tmp"; do
  ends 1 1 "a panic, report path '${at#"$WORK"/}'" "$at" "$WORK/panics$exe"
  ends 0 0 "a clean end, report path '${at#"$WORK"/}'" "$at" "$WORK/counted$exe"
done
ends 1 1 "a panic, report path that opens" "$WORK/report" "$WORK/panics$exe"
if grep -qE '^[0-9]+ [0-9]+' "$WORK/report"; then
  echo "  and the panic's counts are in the report"
else
  fail "the report a panic left holds no counts:" "$WORK/report"
fi

if [ "$(uname -s)" = Linux ]; then
  echo "== what perf writes"
  mkdir -p "$WORK/fake"
  # `perf stat -x ';' -e instructions:u [-o FILE] -- COMMAND...`, writing
  # the file FAKE_PERF names and noting in FAKE_RUNS that it was asked.
  cat > "$WORK/fake/perf" << 'SH'
#!/bin/sh
out=
while [ "$1" != "--" ]; do
  [ "$1" != "-o" ] || out=$2
  shift
done
shift
echo run >> "$FAKE_RUNS"
"$@"
code=$?
if [ -n "$out" ]; then cat "$FAKE_PERF" > "$out"; else cat "$FAKE_PERF" >&2; fi
exit $code
SH
  chmod +x "$WORK/fake/perf"
  export FAKE_RUNS="$WORK/runs" FAKE_PERF="$WORK/perf.csv"
  counting() { # counting <fixture line...> -- <perf args...>
    printf '# started on today\n\n' > "$FAKE_PERF"
    while [ "$1" != "--" ]; do
      printf '%s\n' "$1" >> "$FAKE_PERF"
      shift
    done
    shift
    : > "$FAKE_RUNS"
    PATH="$WORK/fake:$PATH" perf "$@" > out 2>&1
  }
  says() { # says <label> <text>
    if grep -qF -- "$2" out; then
      echo "  $1: \"$2\""
    else
      fail "$1: expected \"$2\":" out
    fi
  }
  counting '<not supported>;;instructions:u;0;100.00;;' -- hello.iyi --runs 3
  says "no counter in this machine" "instructions  not counted"
  if [ "$(wc -l < "$FAKE_RUNS")" -eq 1 ]; then
    echo "  and perf was asked once, by the probe"
  else
    fail "perf counts nothing here and was run $(wc -l < "$FAKE_RUNS") times"
  fi
  counting '<not counted>;;cpu_atom/instructions:u/;0;0.00;;' '1500;;cpu_core/instructions:u/;9;100.00;;' -- hello.iyi
  says "a hybrid CPU, one kind of core used" "instructions  1500"
  counting '500;;cpu_atom/instructions:u/;9;40.00;;' '1000;;cpu_core/instructions:u/;9;60.00;;' -- hello.iyi
  says "a hybrid CPU, both kinds used" "instructions  1500"
  counting '3000;;instructions:u;9;100.00;;' -- hello.iyi --save three.json
  counting '2999;;instructions:u;9;100.00;;' -- hello.iyi --compare three.json
  says "one instruction fewer in 3000" "3000 -> 2999 (-0.0%)"
  counting '2990;;instructions:u;9;100.00;;' -- hello.iyi --compare three.json
  says "ten fewer" "3000 -> 2990 (-0.3%)"
  counting '3010;;instructions:u;9;100.00;;' -- hello.iyi --compare three.json
  says "ten more" "3000 -> 3010 (+0.3%)"
fi

[ "$status" -eq 0 ] && echo "iyi perf: ok"
exit "$status"

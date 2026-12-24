#!/usr/bin/env bash
# Compare the hosted and stage-one compilers on every top-level sample program.
# samples/iyi/*/*.iyi are imported modules, not the entry programs: they are
# exercised through the samples that import them, rather than run standalone.
#
#   bash bench/selfhost_samples_exercise.sh
#   SAMPLES_RAISE=1 bash bench/selfhost_samples_exercise.sh
#
# A same row must remain same. A refusal becoming same, or changing its first
# diagnostic, needs an explicit floor raise; differences are always failures.
#
# Stage one builds natively on macOS arm64, on Linux x86_64 and on Windows
# x86_64. A plain row is darwin's verdict, a path@linux-x86_64 row is Linux
# x86_64's and a path@windows-x86_64 row is Windows x86_64's; a host reads and
# writes only its own rows, under the same rules.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo 'a functional Python interpreter is required' >&2
  exit 1
fi
. "$REPO/bench/lib/mutation.sh" || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-samples.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
cd "$REPO" || exit 1

IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
STAGE1="$WORK/stage1$EXE"
STAGE1_NATIVE="$(native_path "$STAGE1")" || exit 1
FLOOR_FILE="$REPO/bench/selfhost_samples.floor"
RAISE="${SAMPLES_RAISE:-0}"
RESULTS="$WORK/results.tsv"
case "$RAISE" in 0|1) ;; *) echo 'SAMPLES_RAISE must be 0 or 1' >&2; exit 1 ;; esac
FLOOR_SUFFIX=""
[ "$HOST_ID" = linux-x86_64 ] && FLOOR_SUFFIX="@linux-x86_64"
[ "$HOST_ID" = windows-x86_64 ] && FLOOR_SUFFIX="@windows-x86_64"
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
mkdir -p "$WORK/bin" "$WORK/runs"

# This is the same non-release stage-one build as selfhost_stage_one_exercise.
echo '== 1. Building stage one with the hosted compiler'
if ! "$IYI" build -o "$STAGE1_NATIVE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/stage1-build.log" 2>&1; then
  cat "$WORK/stage1-build.log"
  echo 'FAIL: stage one did not build'
  exit 1
fi

# The stage-one command refuses native builds on every host but macOS arm64, Linux x86_64 and Windows x86_64.
# Verify that real refusal rather than presenting an unrun corpus as a pass.
if [ "$HOST_ID" != darwin-arm64 ] && [ "$HOST_ID" != linux-x86_64 ] && [ "$HOST_ID" != windows-x86_64 ]; then
  rc=0
  "$STAGE1" build -o "$WORK_NATIVE/unsupported$EXE" "$REPO_NATIVE/samples/iyi/hello.iyi" > "$WORK/unsupported.log" 2>&1 || rc=$?
  if [ "$rc" -ne 1 ] || ! grep -Fq 'the native backend builds and runs aarch64-apple-darwin, x86_64-unknown-linux-gnu and x86_64-pc-windows-msvc programs, and this host is not one' "$WORK/unsupported.log"; then
    echo 'FAIL: stage one did not report its expected unsupported-host refusal'
    cat "$WORK/unsupported.log"
    exit 1
  fi
  host_limited 'sample build, execution, floors, and mutation proof require a host stage one builds for: macOS arm64, Linux x86_64 or Windows x86_64'
  echo '  stage one refused this unsupported host as expected; sample parity was not measured'
  exit 0
fi

# Diagnostics are compared on their first line only. Remove terminal escapes,
# normalize path separators, replace checkout/scratch roots and addresses, and
# drop trailing spaces: a floor row must survive an editor that strips them.
first_diagnostic() {
  "$PY" - "$1" "$REPO_NATIVE" "$WORK_NATIVE" <<'PY'
import os, re, sys
with open(sys.argv[1], 'rb') as f:
    lines = [re.sub(r'\x1b\[[0-9;]*[A-Za-z]', '', text) for text in f.read().decode('utf-8', 'replace').splitlines()] or ['']
# An error's place and source come before its sentence.
line = next((text for text in lines if text.startswith(('Error: ', 'iyi: panic: '))), lines[0]).replace('\\', '/')
for root in (sys.argv[2], os.path.realpath(sys.argv[2]), sys.argv[3], os.path.realpath(sys.argv[3])):
    root = root.replace('\\', '/').rstrip('/')
    if root:
        line = line.replace(root, '<path>')
line = re.sub(r'0x[0-9a-fA-F]+', '<address>', line)
print(line.replace('\t', ' ').rstrip())
PY
}

# The hosted reference runs for every built sample, including a stage-one
# refusal. When both build, run them in separate scratch directories.
# A timeout or inability to start is an error, never a matching result.
run_pair() {
  local hosted="$1" stage="$2" label="$3" stage_native=""
  mkdir -p "$WORK/runs/$label-hosted" "$WORK/runs/$label-stage1" || return 1
  [ -z "$stage" ] || stage_native="$(native_path "$stage")" || return 1
  "$PY" - "$(native_path "$hosted")" "$stage_native" \
    "$(native_path "$WORK/runs/$label-hosted")" "$(native_path "$WORK/runs/$label-stage1")" <<'PY'
import subprocess, sys
runs = []
programs = [(sys.argv[1], sys.argv[3])]
if sys.argv[2]:
    programs.append((sys.argv[2], sys.argv[4]))
for exe, cwd in programs:
    try:
        run = subprocess.run([exe], cwd=cwd, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as exc:
        print('error\t' + type(exc).__name__ + ': ' + str(exc).replace('\t', ' ').replace('\n', ' '))
        sys.exit(0)
    runs.append((run.returncode, run.stdout, run.stderr))
if len(runs) == 1:
    print('reference\t')
elif runs[0] == runs[1]:
    print('same\t')
else:
    print('different\texit/stdout/stderr differ (hosted exit %s, stage1 exit %s)' % (runs[0][0], runs[1][0]))
PY
}

# Emit one result: path, class, diagnostic, stage-one-build-success (0 or 1).
measure_sample() {
  local stage="$1" sample="$2" tag="$3" hosted built note outcome kind stage_for_run=""
  hosted="$WORK/bin/$tag-hosted$EXE"
  built="$WORK/bin/$tag-stage1$EXE"
  rm -f "$hosted" "$built"
  local hosted_rc=0 stage_rc=0
  "$IYI" build -o "$(native_path "$hosted")" "$sample" > "$WORK/$tag-hosted.build" 2>&1 || hosted_rc=$?
  "$stage" build -o "$(native_path "$built")" "$sample" > "$WORK/$tag-stage1.build" 2>&1 || stage_rc=$?
  if [ "$hosted_rc" -ne 0 ] || [ ! -f "$hosted" ]; then
    note="$(first_diagnostic "$WORK/$tag-hosted.build")"
    printf '%s\terror\thosted build failed (exit %s): %s\t%s\n' "$sample" "$hosted_rc" "$note" "$([ "$stage_rc" -eq 0 ] && [ -f "$built" ] && echo 1 || echo 0)"
    return
  fi
  if [ "$stage_rc" -eq 0 ] && [ -f "$built" ]; then stage_for_run="$built"; fi
  outcome="$(run_pair "$hosted" "$stage_for_run" "$tag")" || outcome=$'error\truntime comparison failed'
  kind="${outcome%%$'\t'*}"
  note="${outcome#*$'\t'}"
  [ "$kind" = "$outcome" ] && note=""
  if [ "$kind" = error ]; then
    printf '%s\terror\t%s\t%s\n' "$sample" "$note" "$([ -n "$stage_for_run" ] && echo 1 || echo 0)"
    return
  fi
  if [ "$stage_rc" -eq 0 ]; then
    if [ -z "$stage_for_run" ]; then
      printf '%s\terror\tstage one exited 0 without an executable\t0\n' "$sample"
      return
    fi
    printf '%s\t%s\t%s\t1\n' "$sample" "$kind" "$note"
  elif [ "$stage_rc" -eq 1 ]; then
    note="$(first_diagnostic "$WORK/$tag-stage1.build")"
    case "$note" in
      'Error: '*|'iyi: panic: '*) printf '%s\trefused\t%s\t0\n' "$sample" "$note" ;;
      *) printf '%s\terror\tstage one exited 1 without a diagnostic: %s\t0\n' "$sample" "$note" ;;
    esac
  else
    note="$(first_diagnostic "$WORK/$tag-stage1.build")"
    printf '%s\terror\tstage one failed unexpectedly (exit %s): %s\t0\n' "$sample" "$stage_rc" "$note"
  fi
}

# The same checker serves the real floor, its temporary controls and the
# source-mutation proof. A raise never permits a regression or a difference.
# check_floor FLOOR RESULTS RAISE NEXT [SUFFIX]: SUFFIX marks this host's rows in FLOOR ("" for darwin's plain rows).
# Rows of another host are not read, and are written to NEXT as they are.
check_floor() {
  "$PY" - "$1" "$2" "$3" "$4" "${5-$FLOOR_SUFFIX}" <<'PY'
import sys
floor_path, results_path, raise_mode, next_path, suffix = sys.argv[1:]

def read_floor(path):
    rows = {}
    others = []
    seen = set()
    with open(path, encoding='utf-8') as f:
        for number, line in enumerate(f, 1):
            line = line.rstrip('\r\n')
            if not line or line.startswith('#'):
                continue
            fields = line.split('\t')
            if (len(fields) not in (2, 3) or fields[0] in seen or
                fields[1] not in ('same', 'refused') or
                (fields[1] == 'same' and len(fields) != 2) or
                (fields[1] == 'refused' and (len(fields) != 3 or not fields[2]))):
                raise ValueError('invalid or duplicate floor row %s:%s' % (path, number))
            seen.add(fields[0])
            sample, at, host = fields[0].partition('@')
            if at + host != suffix:
                others.append((at + host, fields[0], line))
                continue
            rows[sample] = (fields[1], fields[2] if len(fields) == 3 else '')
    return rows, others

def read_results(path):
    rows = {}
    with open(path, encoding='utf-8') as f:
        for number, line in enumerate(f, 1):
            fields = line.rstrip('\r\n').split('\t')
            if len(fields) != 4 or fields[0] in rows or fields[1] not in ('same', 'refused', 'different', 'error') or fields[3] not in ('0', '1'):
                raise ValueError('invalid or duplicate result row %s:%s' % (path, number))
            rows[fields[0]] = (fields[1], fields[2])
    return rows

try:
    (floor, others), results = read_floor(floor_path), read_results(results_path)
except (OSError, ValueError) as exc:
    print('FAIL: ' + str(exc))
    sys.exit(1)
failed = False
if not results:
    print('FAIL: no sample results')
    sys.exit(1)
for sample in sorted(set(floor) - set(results)):
    print('FAIL: floor names a sample not measured: ' + sample)
    failed = True
candidate = dict(floor)
for sample, (actual, note) in sorted(results.items()):
    previous = floor.get(sample)
    if actual in ('different', 'error'):
        print('%s: %s: %s' % (actual.upper(), sample, note))
        failed = True
    elif previous is None:
        print('%s: %s: new sample is %s' % ('raised' if raise_mode == '1' else 'RAISE THE FLOOR', sample, actual))
        candidate[sample] = (actual, note)
        failed |= raise_mode != '1'
    elif previous[0] == 'same' and actual != 'same':
        print('BELOW FLOOR: %s: same -> %s: %s' % (sample, actual, note))
        failed = True
    elif previous[0] == 'refused' and actual == 'same':
        print('%s: %s: refused -> same' % ('raised' if raise_mode == '1' else 'RAISE THE FLOOR', sample))
        candidate[sample] = ('same', '')
        failed |= raise_mode != '1'
    elif actual == 'refused' and previous[1] != note:
        print('%s: %s: %s -> %s' % ('raised' if raise_mode == '1' else 'REFUSAL CHANGED', sample, previous[1], note))
        candidate[sample] = (actual, note)
        failed |= raise_mode != '1'
if failed:
    sys.exit(1)
with open(next_path, 'w', encoding='utf-8', newline='\n') as f:
    f.write('# Stage-one sample floors: path<TAB>same, or path<TAB>refused<TAB>first diagnostic line. A plain path is\n')
    f.write("# darwin's row, path@linux-x86_64 is Linux x86_64's and path@windows-x86_64 is Windows x86_64's; a host reads\n")
    f.write('# and writes only its own rows.\n')
    f.write('# Raise with SAMPLES_RAISE=1 bash bench/selfhost_samples_exercise.sh; a same row never falls.\n')
    lines = list(others)
    for sample, (state, note) in candidate.items():
        lines.append((suffix, sample + suffix, sample + suffix + '\t' + state + ('\t' + note if state == 'refused' else '')))
    for _, _, line in sorted(lines):
        f.write(line + '\n')
PY
}

echo
echo '== 2. Hosted and stage-one sample results'
: > "$RESULTS"
for sample in samples/iyi/*.iyi; do
  [ -f "$sample" ] || continue
  name="${sample##*/}"
  measure_sample "$STAGE1" "$sample" "${name%.iyi}" >> "$RESULTS"
done
"$PY" - "$RESULTS" <<'PY'
import sys
rows = [line.rstrip('\r\n').split('\t') for line in open(sys.argv[1], encoding='utf-8')]
print('  %-34s %-10s %s' % ('sample', 'class', 'first stage-one diagnostic'))
for sample, state, note, built in rows:
    print('  %-34s %-10s %s' % (sample, state, note))
print('  hosted references completed: %d/%d classified samples' %
      (sum(row[1] in ('same', 'refused', 'different') for row in rows), len(rows)))
print('  totals: %d samples, %d built, %d same, %d refused' %
      (len(rows), sum(row[3] == '1' for row in rows),
       sum(row[1] == 'same' for row in rows), sum(row[1] == 'refused' for row in rows)))
PY

echo
echo '== 3. Checking the floor'
status=0
if ! check_floor "$FLOOR_FILE" "$RESULTS" "$RAISE" "$WORK/floor.new"; then status=1; fi
# The floor the mutation proofs are held to: the committed one, or in a raise the one this run writes. A host's
# first raise has no committed rows yet, and a proof needs hello's row to fall from.
PROOF_FLOOR="$FLOOR_FILE"
if [ "$RAISE" = 1 ] && [ "$status" -eq 0 ]; then PROOF_FLOOR="$WORK/floor.new"; fi

# Crystal::IYI_UNSAFE_MODULES is a value, not only a name: bench/fixtures/unsafe_modules is two modules marked
# `@[Unsafe]` that print the list, and stage one's build must print what the hosted build prints (sorted, each
# module once, by its header's path). check_unsafe_modules STAGE TAG returns 0 when they agree, and 1 with a
# `decisive:` line when they do not.
check_unsafe_modules() {
  local stage="$1" tag="$2" hosted="$WORK/bin/$2-hosted$EXE" built="$WORK/bin/$2-stage1$EXE" outcome
  local fixture="$REPO_NATIVE/bench/fixtures/unsafe_modules/main.iyi"
  rm -f "$hosted" "$built"
  if ! "$IYI" build -o "$(native_path "$hosted")" "$fixture" > "$WORK/$tag-hosted.build" 2>&1 || [ ! -f "$hosted" ]; then
    echo "the hosted compiler did not build the fixture: $(first_diagnostic "$WORK/$tag-hosted.build")"
    return 2
  fi
  if ! "$stage" build -o "$(native_path "$built")" "$fixture" > "$WORK/$tag-stage1.build" 2>&1 || [ ! -f "$built" ]; then
    echo "decisive: stage one did not build the fixture: $(first_diagnostic "$WORK/$tag-stage1.build")"
    return 1
  fi
  outcome="$(run_pair "$hosted" "$built" "$tag")" || outcome=$'error\truntime comparison failed'
  case "$outcome" in
    same*) return 0 ;;
    different*)
      echo "decisive: stage one's build lists [$("$built" 2>/dev/null | head -n 1 | tr -d '\r')], the hosted build [$("$hosted" 2>/dev/null | head -n 1 | tr -d '\r')]"
      return 1 ;;
    *) echo "the comparison did not run: ${outcome#*$'\t'}"; return 2 ;;
  esac
}
echo
echo '== 3b. Crystal::IYI_UNSAFE_MODULES against the hosted value'
if check_unsafe_modules "$STAGE1" unsafe-modules > "$WORK/unsafe-modules.log"; then
  echo '  same: stage one and the hosted compiler list the same unsafe modules'
else
  echo '  FAIL: Crystal::IYI_UNSAFE_MODULES'
  sed 's/^/    /' "$WORK/unsafe-modules.log"
  status=1
fi

# x86_64 Linux: three programs run code on parallel tasks and on a thread they start, and stage one's build of each
# must run the same as the hosted build (Go's model: lower/NEEDS.md, "A program that calls C gets libc's threads").
#   libc_threads     calls glibc beyond the C subset (strerror, snprintf, pthread_self, errno). Both compilers make
#                    its threads libc's (IyiThread.program_calls_c?); stage one links it with glibc, so the
#                    executable has an interpreter, and its threads are glibc's pthread_create.
#   calls_c_threads  calls the C subset only. Its threads are libc's in both IRs; stage one's executable is the static
#                    one with no interpreter, and its pthread_create is the C subset's (a raw clone,
#                    native/rt/libc_linux_x86_64.ir), so it names start_by_libc.
#   noc_threads      calls no C: raw clones with the runtime's own TLS block, the static executable with no
#                    interpreter, which names neither start_by_libc nor pthread_create.
# check_c_threads STAGE TAG FIXTURE KIND returns 0 when the run and the executable are as above, 1 with a `decisive:`
# line when they are not, and 2 when the check proves nothing.
check_c_threads() {
  local stage="$1" tag="$2" hosted="$WORK/bin/$2-hosted$EXE" built="$WORK/bin/$2-stage1$EXE" outcome interp
  local fixture="$REPO_NATIVE/bench/fixtures/$3.iyi" kind="$4"
  rm -f "$hosted" "$built"
  if ! "$IYI" build -o "$(native_path "$hosted")" "$fixture" > "$WORK/$tag-hosted.build" 2>&1 || [ ! -f "$hosted" ]; then
    echo "the hosted compiler did not build the fixture: $(first_diagnostic "$WORK/$tag-hosted.build")"
    return 2
  fi
  if [ "$kind" = none ] && LC_ALL=C grep -aq pthread_create "$hosted"; then
    echo "the hosted build starts its threads through libc, so the fixture proves nothing"
    return 2
  elif { [ "$kind" = subset ] || [ "$kind" = libc ]; } && ! LC_ALL=C grep -aq pthread_create "$hosted"; then
    echo "the hosted build does not start its threads through libc, so the fixture proves nothing"
    return 2
  fi
  if ! "$stage" build -o "$(native_path "$built")" "$fixture" > "$WORK/$tag-stage1.build" 2>&1 || [ ! -f "$built" ]; then
    echo "decisive: stage one did not build the fixture: $(first_diagnostic "$WORK/$tag-stage1.build")"
    return 1
  fi
  interp=0
  readelf -lW "$built" 2>/dev/null | grep -q 'INTERP' && interp=1
  case "$kind:$interp" in
    libc:0|libc-link:0) echo "decisive: stage one's build of $3 is static, and it calls glibc beyond the C subset"; return 1 ;;
    subset:1|none:1|static-link:1) echo "decisive: stage one's build of $3 links libc (it has an interpreter), and it calls no C beyond the C subset"; return 1 ;;
  esac
  if [ "$kind" = none ] && LC_ALL=C grep -aqE 'pthread_create|start_by_libc' "$built"; then
    echo "decisive: stage one's build of $3 starts its threads through pthread_create, and it calls no C"
    return 1
  elif [ "$kind" = subset ] && ! LC_ALL=C grep -aq start_by_libc "$built"; then
    echo "decisive: stage one's build of $3 starts its threads by the runtime's own clone, where hosted's are libc's"
    return 1
  fi
  outcome="$(run_pair "$hosted" "$built" "$tag")" || outcome=$'error\truntime comparison failed'
  case "$outcome" in
    same*) return 0 ;;
    different*)
      echo "decisive: stage one's build prints [$("$built" 2>&1 | head -n 1)], the hosted build [$("$hosted" 2>&1 | head -n 1)]: ${outcome#*$'\t'}"
      return 1 ;;
    *)
      # A stage-one build that never ends, where the hosted build does, is the finding (a join that waits forever).
      local hung=0
      timeout 20 "$built" > /dev/null 2>&1 || hung=$?
      if [ "$hung" -eq 124 ] && timeout 20 "$hosted" > /dev/null 2>&1; then
        echo "decisive: stage one's build of $3 does not finish in 20 s, and the hosted build does: ${outcome#*$'\t'}"
        return 1
      fi
      echo "the comparison did not run: ${outcome#*$'\t'}"; return 2 ;;
  esac
}
echo
echo '== 3c. Programs that run threads or link C: glibc, the C subset, or no C'
# libc_pthread_user calls pthread_create and pthread_join itself, so it links glibc although the subset has those
# names. calls_c_tls_threads reads a thread-local's initial value on a thread the subset's pthread_create started.
# libc_ldflags links with ldflags the shell splits into words (a tab, a quoted space); libc_link_m_subset names libm,
# libc's own, and calls only the subset, so it stays static. The last two start no thread of their own.
for c_threads in 'libc_threads libc glibc-linked, its threads glibc'"'"'s' \
                 'libc_pthread_user libc glibc-linked, its own pthread_create glibc'"'"'s' \
                 'calls_c_threads subset static, its threads the C subset'"'"'s pthread_create' \
                 'calls_c_tls_threads subset static, its thread'"'"'s TLS block the C subset'"'"'s copy of the image' \
                 'noc_threads none static, its threads the runtime'"'"'s own clones' \
                 'libc_ldflags libc-link glibc-linked with its ldflags as the shell splits them' \
                 'libc_link_m_subset static-link static, libm being libc'"'"'s own'; do
  read -r fixture kind what <<< "$c_threads"
  if [ "$HOST_ID" != linux-x86_64 ]; then
    host_limited "$fixture: the C subset and the libc link exist on x86_64 Linux only"
  elif check_c_threads "$STAGE1" "$fixture" "$fixture" "$kind" > "$WORK/$fixture.log"; then
    echo "  same: $fixture, $what"
  else
    echo "  FAIL: $fixture ($kind)"
    sed 's/^/    /' "$WORK/$fixture.log"
    status=1
  fi
done

# The C compiler driver's linker writes the names of the objects it is handed in the executable, so a name made anew for
# each link made each build of one program another file.
check_libc_link_twice() {
  local stage="$1" tag="$2" built="$WORK/bin/$2$EXE" turn
  for turn in 1 2; do
    rm -f "$built"
    if ! "$stage" build -o "$(native_path "$built")" "$REPO_NATIVE/bench/fixtures/libc_threads.iyi" > "$WORK/$tag.build" 2>&1 || [ ! -f "$built" ]; then
      echo "stage one did not build libc_threads: $(first_diagnostic "$WORK/$tag.build")"
      return 2
    fi
    mv "$built" "$WORK/$tag.$turn"
  done
  cmp "$WORK/$tag.1" "$WORK/$tag.2" && return 0
  echo 'decisive: two builds of libc_threads, linked by the C compiler, differ'
  return 1
}
if [ "$HOST_ID" != linux-x86_64 ]; then
  host_limited 'two builds linked by the C compiler: the libc link exists on x86_64 Linux only'
elif check_libc_link_twice "$STAGE1" link-twice; then
  echo '  same: libc_threads built twice, byte for byte'
else
  status=1
fi

# bench/fixtures/tls_inherited_threads.iyi: a subclass's copy of a @[ThreadLocal] class variable, made by a fully typed
# def before the typer reaches the annotation, is thread-local as its origin is, and a subclass's own redeclaration
# without the annotation is shared: the hosted build prints the thread-local reading (a started thread sees the copy's
# initial 5). bench/fixtures/tls_lazy_threads.iyi: a lazily initialised thread-local class variable (a subclass's copy,
# a class's own variable read before its declaration in the class body, and one a def reads before a reopened class
# body at the end of the file declares it) is initialised again on a started thread, its flag being thread-local too:
# the hosted build prints the thread's own values (45, 46, 47), not 0. Stage one's build must print the same lines.
check_tls_threads() {
  local stage="$1" tag="$2" hosted="$WORK/bin/$2-hosted$EXE" built="$WORK/bin/$2-stage1$EXE" outcome
  local fixture="$REPO_NATIVE/bench/fixtures/$3.iyi" expected="$4"
  rm -f "$hosted" "$built"
  if ! "$IYI" build -o "$(native_path "$hosted")" "$fixture" > "$WORK/$tag-hosted.build" 2>&1 || [ ! -f "$hosted" ]; then
    echo "the hosted compiler did not build the fixture: $(first_diagnostic "$WORK/$tag-hosted.build")"
    return 2
  fi
  if ! "$hosted" 2>&1 | tr -d '\r' | grep -Fxq "$expected"; then
    echo "the hosted build does not print [$expected], so the fixture proves nothing: [$("$hosted" 2>&1 | sed -n 2p)]"
    return 2
  fi
  if ! "$stage" build -o "$(native_path "$built")" "$fixture" > "$WORK/$tag-stage1.build" 2>&1 || [ ! -f "$built" ]; then
    echo "decisive: stage one did not build the fixture: $(first_diagnostic "$WORK/$tag-stage1.build")"
    return 1
  fi
  outcome="$(run_pair "$hosted" "$built" "$tag")" || outcome=$'error\truntime comparison failed'
  case "$outcome" in
    same*) return 0 ;;
    different*)
      echo "decisive: stage one's build prints [$("$built" 2>&1 | tr '\n' '|')], the hosted build [$("$hosted" 2>&1 | tr '\n' '|')]: ${outcome#*$'\t'}"
      return 1 ;;
    *) echo "the comparison did not run: ${outcome#*$'\t'}"; return 2 ;;
  esac
}
echo
echo '== 3d. Thread-local class variables, inherited and lazily initialised, on a started thread'
if [ "$HOST_ID" != linux-x86_64 ]; then
  host_limited 'tls_inherited_threads, tls_lazy_threads: stage one builds a threaded prelude program on x86_64 Linux only here; lower_globals compares the IR on every host'
else
  if check_tls_threads "$STAGE1" tls-inherited tls_inherited_threads 'thread: base=5 sub=5 own=80' > "$WORK/tls-inherited.log"; then
    echo "  same: a subclass's copy of a thread-local class variable is thread-local in both builds"
  else
    echo '  FAIL: an inherited thread-local class variable'
    sed 's/^/    /' "$WORK/tls-inherited.log"
    status=1
  fi
  if check_tls_threads "$STAGE1" tls-lazy tls_lazy_threads 'thread: sub=45 early=46 late=47' > "$WORK/tls-lazy.log"; then
    echo "  same: a lazily initialised thread-local class variable is initialised again on a started thread in both builds"
  else
    echo '  FAIL: a lazily initialised thread-local class variable'
    sed 's/^/    /' "$WORK/tls-lazy.log"
    status=1
  fi
fi

# Exercise the real floor comparison on temporary floors and measured rows.
echo
echo '== 4. Temporary floor controls'
floor_control() {
  local label="$1" floor_state="$2" floor_note="$3" actual="$4" actual_note="$5" expected="$6" mode="$7"
  if [ "$floor_state" = same ]; then
    printf 'samples/iyi/proof.iyi%s\tsame\n' "$FLOOR_SUFFIX" > "$WORK/control.floor"
  else
    printf 'samples/iyi/proof.iyi%s\trefused\t%s\n' "$FLOOR_SUFFIX" "$floor_note" > "$WORK/control.floor"
  fi
  printf 'samples/iyi/proof.iyi\t%s\t%s\t0\n' "$actual" "$actual_note" > "$WORK/control.results"
  if check_floor "$WORK/control.floor" "$WORK/control.results" "$mode" "$WORK/control.new" > "$WORK/control.log" 2>&1; then
    echo "  FAIL: $label was not rejected"
    return 1
  fi
  if ! grep -Fq "$expected" "$WORK/control.log"; then
    echo "  FAIL: $label failed for the wrong reason"
    cat "$WORK/control.log"
    return 1
  fi
  echo "  caught: $label"
  awk 'NR == 1 { print "    " $0; exit }' "$WORK/control.log"
}
floor_control 'same becomes refused, even in raise mode' same '' refused 'Error: refusal' 'BELOW FLOOR:' 1 || status=1
floor_control 'refused becomes same without a raise' refused 'Error: refusal' same '' 'RAISE THE FLOOR:' 0 || status=1
floor_control 'refusal diagnostic changes without a raise' refused 'Error: before' refused 'Error: after' 'REFUSAL CHANGED:' 0 || status=1
floor_control 'different output is never allowed' same '' different 'exit/stdout/stderr differ' 'DIFFERENT:' 1 || status=1

# A raise must actually record either an improvement or a changed refusal, and
# must leave another host's row as it is: that row says same for a sample this
# host refuses, and it is neither read nor rewritten.
raise_control() {
  local state="$1" note="$2" expected="$3"
  printf 'samples/iyi/proof.iyi%s\trefused\tError: before\n' "$FLOOR_SUFFIX" > "$WORK/control.floor"
  printf 'samples/iyi/proof.iyi@another-host\tsame\n' >> "$WORK/control.floor"
  printf 'samples/iyi/proof.iyi\t%s\t%s\t0\n' "$state" "$note" > "$WORK/control.results"
  if ! check_floor "$WORK/control.floor" "$WORK/control.results" 1 "$WORK/control.new" > "$WORK/control.log" 2>&1 ||
     ! grep -Fxq "$expected" "$WORK/control.new" ||
     ! grep -Fxq $'samples/iyi/proof.iyi@another-host\tsame' "$WORK/control.new"; then
    echo "  FAIL: raise mode did not record $state, or did not keep another host's row"
    cat "$WORK/control.log"
    return 1
  fi
  echo "  passed: raise mode records $state and keeps another host's row"
}
raise_control same '' "samples/iyi/proof.iyi$FLOOR_SUFFIX"$'\tsame' || status=1
raise_control refused 'Error: after' "samples/iyi/proof.iyi$FLOOR_SUFFIX"$'\trefused\tError: after' || status=1

# Mutate a scratch copy of the entry point, not the checkout. The mutant must
# compile, refuse hello in the intended way, and be rejected by the real floor.
echo
echo '== 5. Stage-one source mutation'
mkdir -p "$WORK/mutant/src/compiler"
cp "$REPO/src/compiler/stage1.iyi" "$WORK/mutant/src/compiler/stage1.iyi"
mutation_regresses() {
  local mutant="$WORK/mutant-stage1$EXE" line
  if ! "$IYI" build -o "$(native_path "$mutant")" "$(native_path "$WORK/mutant/src/compiler/stage1.iyi")" > "$WORK/mutant-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/mutant-build.log"
    return 2
  fi
  line="$(measure_sample "$mutant" samples/iyi/hello.iyi mutant-hello)"
  case "$line" in
    $'samples/iyi/hello.iyi\trefused\tError: sample gate mutation\t0') ;;
    *) echo "mutant did not produce the intended refusal: $line"; return 2 ;;
  esac
  awk -F '\t' '$1 != "samples/iyi/hello.iyi"' "$RESULTS" > "$WORK/mutant.results"
  printf '%s\n' "$line" >> "$WORK/mutant.results"
  if check_floor "$PROOF_FLOOR" "$WORK/mutant.results" 0 "$WORK/mutant.floor" > "$WORK/mutant-check.log" 2>&1; then
    echo 'mutant passed the real floor'
    return 0
  fi
  if grep -Fq 'BELOW FLOOR: samples/iyi/hello.iyi: same -> refused: Error: sample gate mutation' "$WORK/mutant-check.log"; then
    echo 'decisive: same hello sample refused by mutated stage one, rejected by the real floor'
    return 1
  fi
  cat "$WORK/mutant-check.log"
  return 2
}
if ! prove_mutation 'stage-one refusal of a same sample' "$WORK/mutant/src/compiler/stage1.iyi" \
  '    status = CommandExecutor.execute(result, {{ env("IYI_CONFIG_PATH") }}, {{ env("IYI_CONFIG_LIBRARY_PATH") }})' \
  $'  STDERR.puts "Error: sample gate mutation"\n  1' -- mutation_regresses; then
  status=1
fi

# A stage one that builds a sample into a program that prints something else
# must be measured as different, and the real floor must reject it with and
# without a raise. The broken copy lowers the literal 42 as 43 (hello prints
# "BEEP 42"); it is the checkout's lowering that is mutated and restored,
# because stage one imports it from there.
mutation_miscompiles() {
  local mutant="$WORK/miscompile-stage1$EXE" line mode
  if ! "$IYI" build -o "$(native_path "$mutant")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/miscompile-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/miscompile-build.log"
    return 2
  fi
  line="$(measure_sample "$mutant" samples/iyi/hello.iyi miscompile-hello)"
  case "$line" in
    $'samples/iyi/hello.iyi\tdifferent\texit/stdout/stderr differ (hosted exit 0, stage1 exit 0)\t1') ;;
    *) echo "mutant did not produce the intended difference: $line"; return 2 ;;
  esac
  awk -F '\t' '$1 != "samples/iyi/hello.iyi"' "$RESULTS" > "$WORK/miscompile.results"
  printf '%s\n' "$line" >> "$WORK/miscompile.results"
  for mode in 0 1; do
    if check_floor "$PROOF_FLOOR" "$WORK/miscompile.results" "$mode" "$WORK/miscompile.floor" > "$WORK/miscompile-check.log" 2>&1; then
      echo "miscompiling mutant passed the real floor (raise mode $mode)"
      return 0
    fi
    if ! grep -Fq 'DIFFERENT: samples/iyi/hello.iyi: exit/stdout/stderr differ' "$WORK/miscompile-check.log"; then
      cat "$WORK/miscompile-check.log"
      return 2
    fi
  done
  echo 'decisive: hello built by the miscompiling stage one prints something else, rejected by the real floor with and without a raise'
  return 1
}
if ! prove_mutation 'stage-one miscompilation of a same sample' "$REPO/src/compiler/lower/lower.iyi" \
  'low.last = low.builder.const_int(ir, node.value.to_i64)' \
  'low.last = low.builder.const_int(ir, node.value == "42" ? 43_i64 : node.value.to_i64)' -- mutation_miscompiles; then
  status=1
fi

# x86_64 Linux only: the two places the lowering treats that target apart. A mutant stage one must refuse hello with
# the diagnostic the mutation predicts, and the real floor must reject that.
mutation_refuses_hello() {
  local want="$1" mutant="$WORK/target-stage1$EXE" line
  if ! "$IYI" build -o "$(native_path "$mutant")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/target-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/target-build.log"
    return 2
  fi
  line="$(measure_sample "$mutant" samples/iyi/hello.iyi target-hello)"
  if [ "$line" != $'samples/iyi/hello.iyi\trefused\t'"$want"$'\t0' ]; then
    echo "mutant did not produce the intended refusal: $line"
    return 2
  fi
  awk -F '\t' '$1 != "samples/iyi/hello.iyi"' "$RESULTS" > "$WORK/target.results"
  printf '%s\n' "$line" >> "$WORK/target.results"
  if check_floor "$PROOF_FLOOR" "$WORK/target.results" 0 "$WORK/target.floor" > "$WORK/target-check.log" 2>&1; then
    echo 'mutant passed the real floor'
    return 0
  fi
  if grep -Fq "BELOW FLOOR: samples/iyi/hello.iyi: same -> refused: $want" "$WORK/target-check.log"; then
    echo "decisive: hello refused by the mutated stage one ($want), rejected by the real floor"
    return 1
  fi
  cat "$WORK/target-check.log"
  return 2
}
# mutation_c_threads FIXTURE KIND PATTERN: builds the mutated stage one and runs 3c's check of FIXTURE against it.
# Decisive (1) when the check is, with a `decisive:` line matching the extended regex PATTERN.
mutation_c_threads() {
  local mutant="$WORK/c-threads-stage1$EXE" rc=0
  if ! "$IYI" build -o "$(native_path "$mutant")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/c-threads-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/c-threads-build.log"
    return 2
  fi
  check_c_threads "$mutant" "mutant-$1" "$1" "$2" > "$WORK/mutant-$1.log" || rc=$?
  cat "$WORK/mutant-$1.log"
  if [ "$rc" -eq 1 ] && grep -Eq "^decisive: $3" "$WORK/mutant-$1.log"; then
    return 1
  fi
  [ "$rc" -eq 0 ] && return 0
  return 2
}
mutation_libc_link_twice() {
  local mutant="$WORK/link-twice-stage1$EXE"
  if ! "$IYI" build -o "$(native_path "$mutant")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/link-twice-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/link-twice-build.log"
    return 2
  fi
  check_libc_link_twice "$mutant" mutant-link-twice
}
# A thread-local class variable's initialised flag declared as a plain global: the started thread finds the flag set
# by the main thread, skips its own initialiser and reads its zero slot (3d, tls_lazy_threads).
mutation_tls_flag_shared() {
  local mutant="$WORK/tls-flag-stage1$EXE" rc=0
  if ! "$IYI" build -o "$(native_path "$mutant")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/tls-flag-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/tls-flag-build.log"
    return 2
  fi
  check_tls_threads "$mutant" tls-flag tls_lazy_threads 'thread: sub=45 early=46 late=47' > "$WORK/tls-flag.log" || rc=$?
  cat "$WORK/tls-flag.log"
  if [ "$rc" -eq 1 ] && grep -Fq '|thread: sub=0 early=0 late=0|' "$WORK/tls-flag.log"; then
    return 1
  fi
  [ "$rc" -eq 0 ] && return 0
  return 2
}
LIBC_TEXT="$REPO/src/compiler/native/rt/libc_linux_amd64_text.iyi"
if [ "$HOST_ID" != linux-x86_64 ]; then
  host_limited 'mutation: IyiThread.program_calls_c? answers no for a program that calls glibc: its detector builds an x86_64 Linux program'
  host_limited 'mutation: IyiThread.program_calls_c? answers yes for a program that calls no C: its detector builds an x86_64 Linux program'
  host_limited "mutation: the prelude's own C calls make a program one that calls C: its detector builds an x86_64 Linux program"
  host_limited 'mutation: a program that calls C beyond the C subset is linked static: its detector builds an x86_64 Linux program'
  host_limited 'mutation: a program that calls no C links libc: its detector builds an x86_64 Linux program'
  host_limited "mutation: the C subset's pthread_create hands the thread its attributes for its argument: its detector builds an x86_64 Linux program"
  host_limited "mutation: the C subset's pthread_create runs the thread from the stack's top, over its TLS block: its detector builds an x86_64 Linux program"
  host_limited "mutation: a program that calls pthread_create itself takes the C subset's: its detector builds an x86_64 Linux program"
  host_limited "mutation: the C subset's thread is cloned without CLONE_CHILD_CLEARTID, so join waits forever: its detector builds an x86_64 Linux program"
  host_limited "mutation: the C subset's pthread_create leaves the thread's TLS block zero, not the image: its detector builds an x86_64 Linux program"
  host_limited "mutation: a lib's ldflags are refused at the lowering on x86_64 Linux: its detector builds an x86_64 Linux program"
  host_limited "mutation: ldflags are split at spaces only, not at tabs: its detector builds an x86_64 Linux program"
  host_limited 'mutation: an object handed to the C compiler is named anew for each link: its detector builds an x86_64 Linux program'
  host_limited "mutation: a quote in ldflags is taken as a character: its detector builds an x86_64 Linux program"
  host_limited "mutation: libm, libc's own, makes a program that calls only the subset link libc: its detector builds an x86_64 Linux program"
  host_limited 'mutation: a thread-local class variable on x86_64 Linux is refused as on other Linux targets: its detector builds an x86_64 Linux program'
  host_limited "mutation: a thread-local class variable's initialised flag is a plain global: its detector builds an x86_64 Linux program"
else
  # Issue #158: glibc called from a raw clone in a glibc process. libc_threads faults or answers wrong.
  if ! prove_mutation 'IyiThread.program_calls_c? answers no for a program that calls glibc' "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_folded_branch(low, node, low.analysed.program.iyi_runs_c? ? then_node : else_node, join_address)' \
    '    codegen_folded_branch(low, node, else_node, join_address)' \
    -- mutation_c_threads libc_threads libc "stage one's build prints"; then
    status=1
  fi
  # The runtime's libc branch types its own pthread calls in thread.iyi; hosted counts no call written in the prelude.
  # Counted, they make every program one that calls C, and one that calls pthread_ functions itself (so it links libc).
  if ! prove_mutation "the prelude's own C calls make a program one that calls C" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '        return if loc.filename.starts_with?(dir + "/")' \
    '        nil' \
    -- mutation_c_threads noc_threads none "stage one's build of noc_threads (starts its threads through pthread_create|links libc)"; then
    status=1
  fi
  if ! prove_mutation 'IyiThread.program_calls_c? answers yes for a program that calls no C' "$REPO/src/compiler/lower/lower.iyi" \
    '    codegen_folded_branch(low, node, low.analysed.program.iyi_runs_c? ? then_node : else_node, join_address)' \
    '    codegen_folded_branch(low, node, then_node, join_address)' \
    -- mutation_c_threads noc_threads none "stage one's build of noc_threads starts its threads through pthread_create"; then
    status=1
  fi
  # libc_ldflags calls zlibVersion and cos and no pthread_ function, so only this decision links it with libc.
  if ! prove_mutation 'a program that calls C beyond the C subset is linked static' "$REPO/src/compiler/native/driver.iyi" \
    '    if names.empty? && asked.empty? # elf-static-link' \
    '    if true # elf-static-link' \
    -- mutation_c_threads libc_ldflags libc-link "stage one did not build the fixture: .*undefined symbol"; then
    status=1
  fi
  if ! prove_mutation 'a program that calls no C links libc' "$REPO/src/compiler/native/driver.iyi" \
    '    if names.empty? && asked.empty? # elf-static-link' \
    '    if false # elf-static-link' \
    -- mutation_c_threads noc_threads none "stage one's build of noc_threads links libc"; then
    status=1
  fi
  if ! prove_mutation "the C subset's pthread_create hands the thread its attributes for its argument" "$LIBC_TEXT" \
    'lines << "  %arg_word = ptrtoint ptr %arg to i64"' \
    'lines << "  %arg_word = ptrtoint ptr %attr to i64"' \
    -- mutation_c_threads calls_c_threads subset "stage one's build prints"; then
    status=1
  fi
  if ! prove_mutation "the C subset's pthread_create runs the thread from the stack's top, over its TLS block" "$LIBC_TEXT" \
    'lines << "  %sp = and i64 %block, -16"' \
    'lines << "  %sp = and i64 %top, -16"' \
    -- mutation_c_threads calls_c_threads subset "stage one's build prints"; then
    status=1
  fi
  # Review P1: the subset's pthread_create refuses a NULL attribute and its join keeps no value; a program's own
  # pthread_create runs wrong on it.
  if ! prove_mutation "a program that calls pthread_create itself takes the C subset's" "$REPO/src/compiler/semantic/main_visitor.iyi" \
    '    if @program.iyi_libc_thread_call.nil? && found.real_name.starts_with?("pthread_") # user-pthread-call' \
    '    if false # user-pthread-call' \
    -- mutation_c_threads libc_pthread_user libc "stage one's build of libc_pthread_user is static"; then
    status=1
  fi
  if ! prove_mutation "the C subset's thread is cloned without CLONE_CHILD_CLEARTID, so join waits forever" "$LIBC_TEXT" \
    'movq $$0x013d0f00, %rdi' \
    'movq $$0x011d0f00, %rdi' \
    -- mutation_c_threads calls_c_threads subset "stage one's build of calls_c_threads does not finish"; then
    status=1
  fi
  if ! prove_mutation "the C subset's pthread_create leaves the thread's TLS block zero, not the image" "$LIBC_TEXT" \
    'lines << "  %init = icmp ult i64 %k, %fsz"' \
    'lines << "  %init = icmp ult i64 %k, 0"' \
    -- mutation_c_threads calls_c_tls_threads subset "stage one's build prints"; then
    status=1
  fi
  if ! prove_mutation "a lib's ldflags are refused at the lowering on x86_64 Linux" "$REPO/src/compiler/lower/call.iyi" \
    '    libs_only = true if elf # elf-ldflags-linked' \
    '    libs_only = false if elf # elf-ldflags-linked' \
    -- mutation_c_threads libc_ldflags libc-link "stage one did not build the fixture"; then
    status=1
  fi
  if ! prove_mutation "ldflags are split at spaces only, not at tabs" "$REPO/src/compiler/native/link/libc_link.iyi" \
    '    if c == 32_u8 || c == 9_u8 || c == 10_u8 # shell-word-separators' \
    '    if c == 32_u8 # shell-word-separators' \
    -- mutation_c_threads libc_ldflags libc-link "stage one did not build the fixture"; then
    status=1
  fi
  if ! prove_mutation "an object handed to the C compiler is named anew for each link" "$REPO/src/compiler/native/link/libc_link.iyi" \
    '    path = "#{dir}/iyi-link-#{k}.o" # link-object-name' \
    '    path = File.tempfile("iyi-link-", ".o")' \
    -- mutation_libc_link_twice; then
    status=1
  fi
  if ! prove_mutation "a quote in ldflags is taken as a character" "$REPO/src/compiler/native/link/libc_link.iyi" \
    '    elsif c == 39_u8' \
    '    elsif c == 0_u8' \
    -- mutation_c_threads libc_ldflags libc-link "stage one did not build the fixture"; then
    status=1
  fi
  if ! prove_mutation "libm, libc's own, makes a program that calls only the subset link libc" "$REPO/src/compiler/native/driver.iyi" \
    '  arg.starts_with?("-l") && libsystem_library?(arg[2, arg.bytesize - 2]) && arg != "-lSystem"' \
    '  false' \
    -- mutation_c_threads libc_link_m_subset static-link "stage one's build of libc_link_m_subset links libc"; then
    status=1
  fi
  if ! prove_mutation 'a thread-local class variable on x86_64 Linux is refused as on other Linux targets' "$REPO/src/compiler/lower/class_var.iyi" \
    '  if low.module.target.linux? && low.module.target.architecture != "x86_64"' \
    '  if low.module.target.linux?' \
    -- mutation_refuses_hello 'Error: lower: thread-local class variable @@cache on Linux reads the thread pointer (hosted get_global, codegen.cr:1648), not ported yet'; then
    status=1
  fi
  if ! prove_mutation "a thread-local class variable's initialised flag is a plain global" "$REPO/src/compiler/lower/class_var.iyi" \
    '  f.tls = cvar_tls_model(low) if cvar.thread_local' \
    '  f.tls = TlsModel::None' \
    -- mutation_tls_flag_shared; then
    status=1
  fi
fi

# x86_64 Windows only: what the typed front end does for the Windows runtime that no other target's prelude asks
# of it. Each mutant stage one must refuse hello with the diagnostic the mutation predicts.
if [ "$HOST_ID" != windows-x86_64 ]; then
  host_limited "mutation: the import libraries the prelude's LibC names for the MSVC link are refused as a link line: its detector builds an x86_64 Windows program"
  host_limited 'mutation: a StaticArray sized by a constant is refused: its detector builds an x86_64 Windows program'
  host_limited "mutation: a proc pointer's expansion is not lowered: its detector builds an x86_64 Windows program"
  host_limited 'mutation: Crystal::IYI_UNSAFE_MODULES is not defined: its detector builds an x86_64 Windows program'
else
  if ! prove_mutation "the import libraries the prelude's LibC names for the MSVC link are refused as a link line" "$REPO/src/compiler/lower/call.iyi" \
    '    libs_only = target.msvc? && !flags.nil? && import_libraries_only?(flags.as(String)) # msvc-import-library-ldflags' \
    '    libs_only = false # msvc-import-library-ldflags' \
    -- mutation_refuses_hello 'iyi: panic: lower: visit(a lib with a link argument ldflags, pkg_config, dll or static (hosted lib.cr, the link line)) (hosted codegen.cr) is not ported yet'; then
    status=1
  fi
  if ! prove_mutation 'a StaticArray sized by a constant is refused' "$REPO/src/compiler/types/lookup.iyi" \
    'if value.is_a?(NumberLiteral) && value.as(NumberLiteral).value.to_i64? # static-array-constant-size' \
    'if false # static-array-constant-size' \
    -- mutation_refuses_hello 'iyi: panic: a constant size of StaticArray is not ported yet'; then
    status=1
  fi
  if ! prove_mutation "a proc pointer's expansion is not lowered" "$REPO/src/compiler/lower/lower.iyi" \
    ' || node.is_a?(Select) || node.is_a?(ProcPointer)' \
    ' || node.is_a?(Select)' \
    -- mutation_refuses_hello 'iyi: panic: lower: visit(ProcPointer) (hosted codegen.cr) is not ported yet'; then
    status=1
  fi
  if ! prove_mutation 'Crystal::IYI_UNSAFE_MODULES is not defined' "$REPO/src/compiler/compiler.iyi" \
    '    prog.define_unsafe_modules(unsafe_modules)' \
    '    nil' \
    -- mutation_refuses_hello 'Error: undefined constant Crystal::IYI_UNSAFE_MODULES'; then
    status=1
  fi
fi

# On every host: a list defined with the wrong value is caught by its value, not by the fault path.
mutation_unsafe_list_differs() {
  local mutant="$WORK/unsafe-stage1$EXE" rc=0
  if ! "$IYI" build -o "$(native_path "$mutant")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/unsafe-build.log" 2>&1; then
    echo 'mutant did not compile; this proves nothing'
    cat "$WORK/unsafe-build.log"
    return 2
  fi
  check_unsafe_modules "$mutant" unsafe-mutant > "$WORK/unsafe-mutant.log" || rc=$?
  cat "$WORK/unsafe-mutant.log"
  [ "$rc" -eq 0 ] && echo 'mutant prints the hosted list'
  return "$rc"
}
if ! prove_mutation 'Crystal::IYI_UNSAFE_MODULES is defined empty' "$REPO/src/compiler/compiler.iyi" \
  '    prog.define_unsafe_modules(unsafe_modules)' \
  '    prog.define_unsafe_modules("")' \
  -- mutation_unsafe_list_differs; then
  status=1
fi

if [ "$status" -eq 0 ] && [ "$RAISE" = 1 ]; then
  cp "$WORK/floor.new" "$FLOOR_FILE"
  echo '  wrote raised sample floor'
fi
echo
if [ "$status" -eq 0 ]; then
  echo 'ALL SELFHOST SAMPLE CHECKS PASSED'
else
  echo 'SELFHOST SAMPLE CHECKS FAILED'
fi
exit "$status"

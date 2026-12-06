#!/usr/bin/env bash
# Build and run the std exercise programs with stage one, holding each result
# to its host's floor. A passing program may not become a refusal.
#
#   bash bench/selfhost_std_programs_exercise.sh
#   SELFHOST_STD_PROGRAMS_RAISE=1 bash bench/selfhost_std_programs_exercise.sh
#   SELFHOST_STD_PROGRAMS='std_text_exercise.iyi std_file_exercise.iyi' bash bench/selfhost_std_programs_exercise.sh
#
# A subset is for investigation only: it does not check or update the floor.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo 'a functional Python interpreter is required' >&2
  exit 1
fi
RAISE="${SELFHOST_STD_PROGRAMS_RAISE:-0}"
case "$RAISE" in 0|1) ;; *) echo 'SELFHOST_STD_PROGRAMS_RAISE must be 0 or 1' >&2; exit 1 ;; esac
if [ -n "${SELFHOST_STD_PROGRAMS:-}" ] && [ "$RAISE" = 1 ]; then
  echo 'FAIL: a subset cannot raise the floor' >&2
  exit 1
fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-std-programs.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
cd "$REPO" || exit 1
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
STAGE1="${SELFHOST_STD_PROGRAMS_STAGE1:-$WORK/stage1$EXE}"
if [ -z "${SELFHOST_STD_PROGRAMS_STAGE1:-}" ]; then
  echo '== 1. Building stage one with the hosted compiler'
  if ! "$IYI" build -o "$(native_path "$STAGE1")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/stage1-build.log" 2>&1; then
    cat "$WORK/stage1-build.log"
    echo 'FAIL: stage one did not build'
    exit 1
  fi
else
  echo '== 1. Using the named stage-one compiler'
fi
if [ ! -f "$STAGE1" ]; then
  echo 'FAIL: stage-one compiler is missing' >&2
  exit 1
fi
STAGE1_NATIVE="$(native_path "$STAGE1")" || exit 1
FLOOR_SUFFIX=""
[ "$HOST_ID" = linux-x86_64 ] && FLOOR_SUFFIX='@linux-x86_64'
[ "$HOST_ID" = windows-x86_64 ] && FLOOR_SUFFIX='@windows-x86_64'

if [ "$HOST_ID" != darwin-arm64 ] && [ "$HOST_ID" != linux-x86_64 ] && [ "$HOST_ID" != windows-x86_64 ]; then
  rc=0
  "$STAGE1" build -o "$WORK_NATIVE/unsupported$EXE" "$REPO_NATIVE/samples/iyi/hello.iyi" > "$WORK/unsupported.log" 2>&1 || rc=$?
  if [ "$rc" -ne 1 ] || ! grep -Fq 'the native backend builds and runs aarch64-apple-darwin, x86_64-unknown-linux-gnu and x86_64-pc-windows-msvc programs, and this host is not one' "$WORK/unsupported.log"; then
    echo 'FAIL: stage one did not report its expected unsupported-host refusal'
    cat "$WORK/unsupported.log"
    exit 1
  fi
  host_limited 'std program builds and floors require macOS arm64, Linux x86_64 or Windows x86_64'
  exit 0
fi

echo
echo '== 2. Stage-one standard library programs'
"$PY" - "$REPO_NATIVE" "$WORK_NATIVE" "$STAGE1_NATIVE" "$FLOOR_SUFFIX" "$RAISE" "${SELFHOST_STD_PROGRAMS:-}" "$EXE" <<'PY'
import contextlib
import io
import os
import re
import signal
import subprocess
import sys
from pathlib import Path

repo, work, stage = map(Path, sys.argv[1:4])
suffix, raise_mode, subset, exe_suffix = sys.argv[4:]
floor_path = repo / 'bench' / 'selfhost_std_programs.floor'
marker = b'ALL CHECKS PASSED'
programs = sorted((repo / 'bench').glob('std_*_exercise.iyi'))
if not programs:
    sys.exit('FAIL: no standard library exercise programs found')
if subset:
    requested = subset.replace(',', ' ').split()
    if not requested:
        sys.exit('FAIL: the subset must name at least one program')
    known = {p.name: p for p in programs}
    selected = []
    for item in requested:
        name = item[6:] if item.startswith('bench/') else item
        if name not in known:
            sys.exit('FAIL: unknown standard library exercise: ' + item)
        if known[name] in selected:
            sys.exit('FAIL: repeated standard library exercise: ' + item)
        selected.append(known[name])
    programs = selected

# The compiler and each program have separate deadlines. The output goes to a
# file so that a timed-out descendant cannot hold a pipe open after its parent.
build_seconds = 120
run_seconds = 300
base_env = os.environ.copy()
base_env['IYI_PATH'] = os.pathsep.join((str(repo / 'src'), str(repo / 'samples' / 'iyi')))
base_env['IYI_CACHE_DIR'] = str(work / 'cache')
base_env['LC_ALL'] = 'C'
base_env.pop('IYI_MATH_FMA_DOUBLES', None)
base_env.pop('IYI_MATH_FMA_SINGLES', None)
base_env.pop('IYI_OBSERVE', None)
base_env.pop('USER_EXPECT', None)


def run_command(argv, directory, env, log, deadline):
    with log.open('wb') as out:
        try:
            options = {'start_new_session': True} if os.name != 'nt' else {'creationflags': subprocess.CREATE_NEW_PROCESS_GROUP}
            process = subprocess.Popen([str(v) for v in argv], cwd=directory, env=env,
                                       stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, **options)
            try:
                return process.wait(timeout=deadline), ''
            except subprocess.TimeoutExpired:
                if os.name == 'nt':
                    try:
                        subprocess.run(['taskkill', '/PID', str(process.pid), '/T', '/F'],
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False)
                    except (OSError, subprocess.TimeoutExpired):
                        pass
                    if process.poll() is None:
                        process.kill()
                else:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                process.wait()
                return None, 'deadline exceeded'
        except OSError as exc:
            return None, '%s: %s' % (type(exc).__name__, exc)


def first_line(log, fallback):
    with log.open('rb') as f:
        line = f.readline().decode('utf-8', 'replace').rstrip('\r\n')
    line = re.sub(r'\x1b\[[0-9;]*[A-Za-z]', '', line).replace('\\', '/')
    for root in (repo, work):
        for text in (str(root), os.path.realpath(root)):
            line = line.replace(text.replace('\\', '/').rstrip('/'), '<path>')
    line = re.sub(r'0x[0-9a-fA-F]+', '<address>', line).replace('\t', ' ').rstrip()
    return line or fallback


def arguments(source, run_dir, env):
    name = source.name
    sandbox = run_dir / 'sandbox'
    sandbox.mkdir()
    if name in ('std_file_exercise.iyi', 'std_errno_exercise.iyi'):
        if name == 'std_file_exercise.iyi':
            env['IYI_FILE_SANDBOX'] = str(sandbox)
            env['TMPDIR'] = str(sandbox)
        return [sandbox], ''
    if name in ('std_html_exercise.iyi', 'std_io_exercise.iyi'):
        return [run_dir], ''
    if name == 'std_autocert_exercise.iyi':
        return [run_dir / 'local-cache'], ''
    if name == 'std_hpke_exercise.iyi':
        return ['data', repo / 'bench/std_hpke_fixture/rfc9180_vectors.json'], ''
    if name == 'std_mlkem_exercise.iyi':
        return ['data', repo / 'bench/std_mlkem_fixture/acvp_ml_kem_768.json'], ''
    if name == 'std_fuzz_exercise.iyi':
        return ['all', '4000'], ''
    if name == 'std_regex_exercise.iyi':
        return ['data', sandbox / 'cases.txt', sandbox / 'groups.txt'], 'driver corpus was not supplied'
    # These drivers generate external corpora or start a server and coordinate
    # it with the program. Do not count their shorter standalone mode as a pass.
    needs_data = {'std_bzip2_exercise.iyi', 'std_compress_exercise.iyi', 'std_png_exercise.iyi',
                  'std_shlex_exercise.iyi', 'std_xz_exercise.iyi', 'std_zstd_exercise.iyi',
                  'std_secure_dns_exercise.iyi'}
    if name in needs_data:
        return ['data', sandbox], 'driver fixture or server was not supplied'
    if name in ('std_tar_exercise.iyi', 'std_zip_exercise.iyi'):
        return [sandbox], 'driver fixture was not supplied'
    if name == 'std_signal_exercise.iyi':
        return [], 'driver signal process was not supplied'
    if name == 'std_math_exercise.iyi':
        return [], 'driver oracle and generated inputs were not supplied'
    if name == 'std_file_utils_exercise.iyi':
        return [], 'driver cross-device fixture was not supplied'
    return [], ''


def measure(source, tag, original=None):
    run_dir = work / tag
    run_dir.mkdir()
    binary = run_dir / ('program' + exe_suffix)
    build_log, run_log = run_dir / 'build.log', run_dir / 'run.log'
    env = base_env.copy()
    for key in ('TMPDIR', 'TMP', 'TEMP'):
        env[key] = str(run_dir)
    env['TEST_SANDBOX'] = str(run_dir / 'test-sandbox')
    env['FILE_UTILS_OTHER_DEVICE'] = str(run_dir)
    source_name = (original or source).name
    flags = []
    if source_name == 'std_observe_exercise.iyi':
        flags.append('-Diyi_observe')
        env['IYI_OBSERVE'] = str(run_dir / 'observe.trace')
    rc, problem = run_command([stage, 'build', *flags, '-o', binary, source], repo, env, build_log, build_seconds)
    if rc != 0 or not binary.is_file():
        fallback = 'build ' + (problem or ('exited %s without an executable' % rc))
        return 'refused', first_line(build_log, fallback), 'build'
    args, missing = arguments(original or source, run_dir, env)
    rc, problem = run_command([binary, *args], run_dir, env, run_log, run_seconds)
    if rc != 0:
        fallback = 'run ' + (problem or ('exited %s' % rc))
        return 'refused', first_line(run_log, fallback), 'run'
    if missing:
        return 'refused', first_line(run_log, missing), 'fixture'
    if marker in source.read_bytes():
        with run_log.open('rb') as output:
            found = any(line.strip() == marker for line in output)
        if not found:
            return 'refused', first_line(run_log, 'required success line was not printed'), 'marker'
    return 'passes', '', 'run'


def read_floor(path):
    own, other, seen = {}, [], set()
    with path.open(encoding='utf-8') as f:
        for number, line in enumerate(f, 1):
            line = line.rstrip('\r\n')
            if not line or line.startswith('#'):
                continue
            fields = line.split('\t')
            if (len(fields) not in (2, 3) or fields[0] in seen or fields[1] not in ('passes', 'refused')
                    or (fields[1] == 'passes' and len(fields) != 2)
                    or (fields[1] == 'refused' and (len(fields) != 3 or not fields[2]))):
                raise ValueError('invalid or duplicate floor row %s:%s' % (path, number))
            seen.add(fields[0])
            name, at, host = fields[0].partition('@')
            if at + host == suffix:
                own[name] = (fields[1], fields[2] if len(fields) == 3 else '')
            else:
                other.append((at + host, fields[0], line))
    return own, other


def check_floor(path, results, raising, next_path):
    try:
        floor, other = read_floor(path)
    except (OSError, ValueError) as exc:
        print('FAIL: ' + str(exc))
        return False
    if not results:
        print('FAIL: no program results')
        return False
    failed = False
    for name in sorted(set(floor) - set(results)):
        print('FAIL: floor names a program not measured: ' + name)
        failed = True
    candidate = dict(floor)
    for name, (actual, note, _) in sorted(results.items()):
        previous = floor.get(name)
        if previous is None:
            print('%s: %s: new program is %s' % ('raised' if raising else 'RAISE THE FLOOR', name, actual))
            candidate[name] = (actual, note)
            failed |= not raising
        elif previous[0] == 'passes' and actual != 'passes':
            print('BELOW FLOOR: %s: passes -> refused: %s' % (name, note))
            failed = True
        elif previous[0] == 'refused' and actual == 'passes':
            print('%s: %s: refused -> passes' % ('raised' if raising else 'RAISE THE FLOOR', name))
            candidate[name] = ('passes', '')
            failed |= not raising
        elif actual == 'refused' and previous[1] != note:
            print('%s: %s: %s -> %s' % ('raised' if raising else 'REFUSAL CHANGED', name, previous[1], note))
            candidate[name] = (actual, note)
            failed |= not raising
    if failed:
        return False
    with next_path.open('w', encoding='utf-8', newline='\n') as out:
        out.write('# Stage-one std program floors: path<TAB>passes, or path<TAB>refused<TAB>first diagnostic line.\n')
        out.write('# A plain path is darwin; @linux-x86_64 and @windows-x86_64 name those hosts. Each host writes only its rows.\n')
        out.write('# Raise with SELFHOST_STD_PROGRAMS_RAISE=1 bash bench/selfhost_std_programs_exercise.sh; a passes row never falls.\n')
        rows = list(other)
        for name, (state, note) in candidate.items():
            key = name + suffix
            rows.append((suffix, key, key + '\t' + state + ('\t' + note if state == 'refused' else '')))
        for _, _, row in sorted(rows):
            out.write(row + '\n')
    return True

def rejects_for(path, results, raising, expected):
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        accepted = check_floor(path, results, raising, work / 'control.next')
    text = output.getvalue()
    if accepted or expected not in text:
        print('  FAIL: control gave the wrong result: ' + text.strip())
        return False
    print('    ' + text.splitlines()[0])
    return True



results = {}
for index, source in enumerate(programs):
    name = 'bench/' + source.name
    result = measure(source, 'program-%d' % index)
    results[name] = result
    print('  %s\t%s%s' % (name, result[0], '\t' + result[1] if result[1] else ''), flush=True)
print('  totals: %d programs, %d passes, %d refused' %
      (len(results), sum(r[0] == 'passes' for r in results.values()), sum(r[0] == 'refused' for r in results.values())), flush=True)
if subset:
    print('SUBSET ONLY: floor was not checked or changed')
    sys.exit(0)

print('\n== 3. Checking the floor')
next_floor = work / 'floor.new'
status = check_floor(floor_path, results, raise_mode == '1', next_floor)

print('\n== 4. Controls')
passes = [name for name, result in results.items() if result[0] == 'passes']
control_floor, control_next = work / 'control.floor', work / 'control.next'
if not passes:
    print('FAIL: no passing program is available for the controls')
    status = False
else:
    name = passes[0]
    actual = results[name]
    control_floor.write_text(name + suffix + '\trefused\tbefore\n', encoding='utf-8')
    if not rejects_for(control_floor, {name: actual}, False, 'RAISE THE FLOOR:'):
        print('FAIL: a refused program passing without a raise was accepted')
        status = False
    else:
        print('  caught: a passing program listed as refused needs a raise')

    control_floor.write_text('', encoding='utf-8')
    if not rejects_for(control_floor, {name: actual}, False, 'RAISE THE FLOOR:'):
        print('FAIL: a program without a floor row was accepted')
        status = False
    else:
        print('  caught: a program without a floor row')

    control_floor.write_text(name + suffix + '\trefused\tbefore\n', encoding='utf-8')
    changed = {name: ('refused', 'after', 'build')}
    if not rejects_for(control_floor, changed, False, 'REFUSAL CHANGED:'):
        print('FAIL: a changed refusal was accepted without a raise')
        status = False
    else:
        print('  caught: a changed refusal needs a raise')

    # Use the real passing program, with a false assertion in a scratch copy.
    # A compile failure cannot stand in for a failing execution.
    proved = False
    for index, candidate in enumerate(passes):
        source = repo / candidate
        text = source.read_bytes()
        assertion = (b'\nassert_true false, "std program floor control"\n'
                     if b'def assert_true(cond : Bool, msg : String)' in text
                     else b'\nraise "ASSERTION FAILED: std program floor control" unless false\n')
        copy = work / ('mutation-%d.iyi' % index)
        copy.write_bytes(text + assertion)
        result = measure(copy, 'mutation-%d' % index, source)
        log = work / ('mutation-%d' % index) / 'run.log'
        if result[0] != 'refused' or result[2] != 'run' or b'std program floor control' not in log.read_bytes():
            continue
        control_floor.write_text(candidate + suffix + '\tpasses\n', encoding='utf-8')
        if not rejects_for(control_floor, {candidate: result}, True, 'BELOW FLOOR:'):
            print('FAIL: the false assertion was accepted as passing')
            status = False
        else:
            print('  caught: a false assertion falls below a passing floor')
            proved = True
        break
    if not proved:
        print('FAIL: no passing program ran the false assertion control')
        status = False

    # Keep the expected marker in the source, but remove it from the output.
    marker_caught = False
    for index, candidate in enumerate(passes):
        source = repo / candidate
        text = source.read_bytes()
        if marker not in text:
            continue
        copy = work / ('marker-%d.iyi' % index)
        copy.write_bytes(text.replace(marker, b'CONTROL SENTINEL REMOVED') + b'\n# ALL CHECKS PASSED\n')
        result = measure(copy, 'marker-%d' % index, source)
        if result[0] != 'refused' or result[2] != 'marker':
            continue
        control_floor.write_text(candidate + suffix + '\tpasses\n', encoding='utf-8')
        if rejects_for(control_floor, {candidate: result}, True, 'BELOW FLOOR:'):
            print('  caught: a missing success line falls below a passing floor')
            marker_caught = True
        break
    if not marker_caught:
        print('FAIL: no passing program demonstrated a missing success line')
        status = False

    control_floor.write_text(name + suffix + '\trefused\tbefore\n' +
                             name + '@another-host\tpasses\n', encoding='utf-8')
    if not check_floor(control_floor, {name: actual}, True, control_next):
        print('FAIL: a passing program could not raise the floor')
        status = False
    else:
        updated = control_next.read_text(encoding='utf-8').splitlines()
        if name + suffix + '\tpasses' not in updated or name + '@another-host\tpasses' not in updated:
            print('FAIL: a raise failed to retain another host or record the pass')
            status = False
        else:
            print('  passed: a raise records the pass and retains another host')

    control_floor.write_text(name + suffix + '\trefused\tbefore\n' +
                             name + '@another-host\tpasses\n', encoding='utf-8')
    if (not check_floor(control_floor, changed, True, control_next) or
            name + suffix + '\trefused\tafter' not in control_next.read_text(encoding='utf-8').splitlines() or
            name + '@another-host\tpasses' not in control_next.read_text(encoding='utf-8').splitlines()):
        print('FAIL: a changed refusal was not raised or another host was changed')
        status = False
    else:
        print('  passed: a raise records the changed refusal and retains another host')

if status and raise_mode == '1':
    floor_path.write_bytes(next_floor.read_bytes())
    print('  wrote raised standard library program floor')
print('\n' + ('ALL SELFHOST STD PROGRAM CHECKS PASSED' if status else 'SELFHOST STD PROGRAM CHECKS FAILED'))
sys.exit(0 if status else 1)
PY

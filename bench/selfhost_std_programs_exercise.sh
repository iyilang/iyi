#!/usr/bin/env bash
# Build and run the std exercise programs with stage one. A hosted build judges
# a runtime failure before the gate records it as a stage-one failure.
#
#   bash bench/selfhost_std_programs_exercise.sh
#   SELFHOST_STD_PROGRAMS_RAISE=1 bash bench/selfhost_std_programs_exercise.sh
#   SELFHOST_STD_PROGRAMS_ORACLE=1 bash bench/selfhost_std_programs_exercise.sh
#   SELFHOST_STD_PROGRAMS='std_text_exercise.iyi std_file_exercise.iyi' bash bench/selfhost_std_programs_exercise.sh
#   SELFHOST_STD_PROGRAMS_MATRIX=1 bash bench/selfhost_std_programs_exercise.sh      (the call matrix alone)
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
ORACLE="${SELFHOST_STD_PROGRAMS_ORACLE:-0}"
case "$RAISE" in 0|1) ;; *) echo 'SELFHOST_STD_PROGRAMS_RAISE must be 0 or 1' >&2; exit 1 ;; esac
case "$ORACLE" in 0|1) ;; *) echo 'SELFHOST_STD_PROGRAMS_ORACLE must be 0 or 1' >&2; exit 1 ;; esac
if [ -n "${SELFHOST_STD_PROGRAMS:-}" ] && [ "$RAISE" = 1 ]; then
  echo 'FAIL: a subset cannot raise the floor' >&2
  exit 1
fi
if [ "$ORACLE" = 1 ] && { [ "$RAISE" = 1 ] || [ -n "${SELFHOST_STD_PROGRAMS:-}" ]; }; then
  echo 'FAIL: the hosted-only run requires the whole program set and cannot raise the floor' >&2
  exit 1
fi
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-std-programs.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)" || exit 1
trap 'chmod -R u+w "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
export LC_ALL=C
cd "$REPO" || exit 1
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
# Native Python on Windows cannot execute the shell wrapper. The executable is
# the same one bin/iyi selects, unless the caller names another compiler.
if [ "$HOST_OS" = windows ] && [ -z "${IYI_COMPILER:-}" ]; then
  HOSTED="$REPO/.build/iyi.exe"
else
  HOSTED="$IYI"
fi
HOSTED_NATIVE="$(native_path "$HOSTED")" || exit 1
STAGE1="$WORK/stage1$EXE"
if [ "$ORACLE" = 0 ]; then
  echo '== 1. Building stage one with the hosted compiler'
  if ! "$IYI" build -o "$(native_path "$STAGE1")" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/stage1-build.log" 2>&1; then
    cat "$WORK/stage1-build.log"
    echo 'FAIL: stage one did not build'
    exit 1
  fi
  if [ ! -f "$STAGE1" ]; then
    echo 'FAIL: stage-one compiler is missing' >&2
    exit 1
  fi
fi
STAGE1_NATIVE="$(native_path "$STAGE1")" || exit 1
FLOOR_SUFFIX=""
[ "$HOST_ID" = linux-x86_64 ] && FLOOR_SUFFIX='@linux-x86_64'
[ "$HOST_ID" = windows-x86_64 ] && FLOOR_SUFFIX='@windows-x86_64'

if [ "$ORACLE" = 0 ] && [ "$HOST_ID" != darwin-arm64 ] && [ "$HOST_ID" != linux-x86_64 ] && [ "$HOST_ID" != windows-x86_64 ]; then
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
echo '== 2. Standard library programs'
"$PY" - "$REPO_NATIVE" "$WORK_NATIVE" "$STAGE1_NATIVE" "$HOSTED_NATIVE" "$FLOOR_SUFFIX" "$RAISE" "$ORACLE" "${SELFHOST_STD_PROGRAMS:-}" "$EXE" "${SELFHOST_STD_PROGRAMS_MATRIX:-0}" <<'PY'
import concurrent.futures
import contextlib
import io
import os
import re
import signal
import subprocess
import sys
from pathlib import Path

repo, work, stage, hosted = map(Path, sys.argv[1:5])
suffix, raise_mode, oracle_mode, subset, exe_suffix, matrix_mode = sys.argv[5:]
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

build_seconds = 300
run_seconds = 300
base_env = os.environ.copy()
base_env['IYI_PATH'] = os.pathsep.join((str(repo / 'src'), str(repo / 'samples' / 'iyi')))
base_env['IYI_CACHE_DIR'] = str(work / 'cache')
base_env['LC_ALL'] = 'C'
for key in ('IYI_MATH_FMA_DOUBLES', 'IYI_MATH_FMA_SINGLES', 'IYI_OBSERVE', 'USER_EXPECT'):
    base_env.pop(key, None)


def run_command(argv, directory, env, log, deadline):
    # A file, rather than a pipe, prevents a timed-out descendant from holding
    # the parent in communicate after its deadline.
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


def normalize(line):
    line = line.decode('utf-8', 'replace').rstrip('\r\n')
    line = re.sub(r'\x1b\[[0-9;]*[A-Za-z]', '', line).replace('\\', '/')
    for root in (repo, work):
        for text in (str(root), os.path.realpath(root)):
            line = line.replace(text.replace('\\', '/').rstrip('/'), '<path>')
    return re.sub(r'0x[0-9a-fA-F]+', '<address>', line).replace('\t', ' ').rstrip()


def first_line(log, fallback):
    with log.open('rb') as f:
        line = normalize(f.readline())
    return line or fallback


# A refusal is its `Error:` line: the line about --error-trace and the place, which hosted's form writes above it, do not count.
def build_diagnostic(log, fallback):
    with log.open('rb') as f:
        for raw in f:
            line = normalize(raw)
            if line.startswith('Error: '):
                return line
    return first_line(log, fallback)


def runtime_diagnostic(log, fallback):
    with log.open('rb') as f:
        for raw in f:
            line = normalize(raw)
            if line.startswith('iyi: panic:') or 'ASSERTION FAILED' in line or 'Unhandled exception' in line:
                return line
    return fallback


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
    without = {
        'std_bzip2_exercise.iyi': 'generated compression fixtures',
        'std_compress_exercise.iyi': 'generated compression fixtures',
        'std_png_exercise.iyi': 'generated image fixtures',
        'std_regex_exercise.iyi': 'generated regular expression corpora',
        'std_secure_dns_exercise.iyi': 'the scripted DNS servers',
        'std_shlex_exercise.iyi': 'the generated shell splitting corpus',
        'std_signal_exercise.iyi': 'the external signal process',
        'std_tar_exercise.iyi': 'generated archive fixtures',
        'std_xz_exercise.iyi': 'generated compression fixtures',
        'std_zip_exercise.iyi': 'generated archive fixtures',
        'std_zstd_exercise.iyi': 'generated compression fixtures',
        'std_math_exercise.iyi': 'the generated math oracle and inputs',
        'std_file_utils_exercise.iyi': 'the cross-device fixture',
        'std_quic_core_exercise.iyi': 'the generated test certificates',
        'std_quic_endpoint_exercise.iyi': 'the generated test certificates',
        'std_http3_exercise.iyi': 'the generated test certificates',
        'std_http3_lifecycle_exercise.iyi': 'the generated test certificates',
        'std_http3_client_exercise.iyi': 'the generated test certificates',
        'std_http3_server_exercise.iyi': 'the generated test certificates',
        'std_http3_shutdown_exercise.iyi': 'the generated test certificates',
        'std_alt_svc_client_exercise.iyi': 'the generated test certificates',
    }
    missing = without.get(name)
    return [], 'without ' + missing if missing else ''


def execute(compiler, source, tag, original=None):
    run_dir = work / tag
    run_dir.mkdir()
    binary = run_dir / ('program' + exe_suffix)
    build_log, run_log = run_dir / 'build.log', run_dir / 'run.log'
    env = base_env.copy()
    for key in ('TMPDIR', 'TMP', 'TEMP', 'PWD'):
        env[key] = str(run_dir)
    env['TEST_SANDBOX'] = str(run_dir / 'test-sandbox')
    env['FILE_UTILS_OTHER_DEVICE'] = str(run_dir)
    source_name = (original or source).name
    flags = []
    if source_name == 'std_observe_exercise.iyi':
        flags.append('-Diyi_observe')
        env['IYI_OBSERVE'] = str(run_dir / 'observe.trace')
    rc, problem = run_command([compiler, 'build', *flags, '-o', binary, source], repo, env, build_log, build_seconds)
    if rc != 0 or not binary.is_file():
        fallback = 'build ' + (problem or ('exited %s without an executable' % rc))
        return 'refused', build_diagnostic(build_log, fallback)
    args, note = arguments(original or source, run_dir, env)
    rc, problem = run_command([binary, *args], run_dir, env, run_log, run_seconds)
    if rc != 0:
        fallback = problem or ('exit %s' % rc)
        return 'fails', runtime_diagnostic(run_log, fallback)
    if marker in source.read_bytes():
        with run_log.open('rb') as output:
            found = any(line.strip() == marker for line in output)
        if not found:
            return 'fails', runtime_diagnostic(run_log, 'no success line')
    return 'passes', note


def measure(source, tag, name, previous=None, original=None):
    result = execute(stage, source, tag + '-stage', original)
    if result[0] == 'fails' and (previous is None or previous[0] != 'passes'):
        reference = execute(hosted, source, tag + '-hosted', original)
        if reference[0] == 'refused':
            print('FAIL: %s did not build with the hosted compiler: %s' % (name, reference[1]))
            return 'error', result[1]
        if reference[0] != 'passes':
            print('FAIL: %s fails when built by the hosted compiler too: this gate does not give it what its driver does' % name)
            print('  stage one: %s; hosted: %s: %s' % (result[1], reference[0], reference[1]))
            return 'error', result[1]
    return result


def read_floor(path):
    own, other, seen = {}, [], set()
    with path.open(encoding='utf-8') as f:
        for number, line in enumerate(f, 1):
            line = line.rstrip('\r\n')
            if not line or line.startswith('#'):
                continue
            fields = line.split('\t')
            if (len(fields) not in (2, 3) or fields[0] in seen or fields[1] not in ('passes', 'fails', 'refused')
                    or (fields[1] == 'passes' and len(fields) == 3 and not fields[2].startswith('without '))
                    or (fields[1] != 'passes' and (len(fields) != 3 or not fields[2]))):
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
    for name, (actual, note) in sorted(results.items()):
        previous = floor.get(name)
        if actual == 'error':
            if previous is None:
                print('UNLISTED: %s: error%s' % (name, ': ' + note if note else ''))
            failed = True
            continue
        if previous is None:
            if raising:
                print('raised: %s: new program is %s' % (name, actual))
                candidate[name] = (actual, note)
            else:
                print('UNLISTED: %s: %s%s' % (name, actual, ': ' + note if note else ''))
        elif previous[0] == 'passes' and actual != 'passes':
            print('BELOW FLOOR: %s: passes -> %s: %s' % (name, actual, note))
            failed = True
        elif previous[0] != actual:
            print('%s: %s: %s -> %s' % ('raised' if raising else 'RAISE THE FLOOR', name, previous[0], actual))
            candidate[name] = (actual, note)
            failed |= not raising
        elif actual == 'refused' and previous[1] != note:
            print('%s: %s: %s -> %s' % ('raised' if raising else 'REFUSAL CHANGED', name, previous[1], note))
            candidate[name] = (actual, note)
            failed |= not raising
        elif actual == 'passes' and previous[1] != note:
            print('%s: %s: pass note %r -> %r' % ('raised' if raising else 'RAISE THE FLOOR', name, previous[1], note))
            candidate[name] = (actual, note)
            failed |= not raising
        elif actual == 'fails':
            candidate[name] = (actual, note)
    if failed:
        return False
    with next_path.open('w', encoding='utf-8', newline='\n') as out:
        out.write('# Stage-one std programs: path<TAB>passes, path<TAB>fails<TAB>runtime diagnostic, or path<TAB>refused<TAB>build diagnostic.\n')
        out.write('# A passes row may say "without ..." when the driver supplies inputs the gate did not use.\n')
        out.write('# A plain path is darwin; @linux-x86_64 and @windows-x86_64 name those hosts. Each host writes only its rows.\n')
        out.write('# Raise with SELFHOST_STD_PROGRAMS_RAISE=1 bash bench/selfhost_std_programs_exercise.sh; a passes row never falls.\n')
        rows = list(other)
        for name, (state, note) in candidate.items():
            key = name + suffix
            rows.append((suffix, key, key + '\t' + state + ('\t' + note if note else '')))
        for _, _, row in sorted(rows):
            out.write(row + '\n')
    return True

def totals(results, floor):
    passes = sum(r[0] == 'passes' for r in results.values())
    without = sum(r[0] == 'passes' and bool(r[1]) for r in results.values())
    fails = sum(r[0] == 'fails' for r in results.values())
    refused = sum(r[0] == 'refused' for r in results.values())
    unlisted = 'unlisted not checked' if floor is None else '%d unlisted' % sum(name not in floor for name in results)
    return ('%d programs, %d passes (%d without driver inputs), %d fails, %d refused, %s' %
            (len(results), passes, without, fails, refused, unlisted))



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


def matrix_answers(compiler, source, tag):
    state, note = execute(compiler, source, tag)
    log = work / tag / 'run.log'
    return state, note, log.read_bytes() if log.is_file() else b''


def matrix_verdict(source, tag):
    # Hosted judges: a program it refuses, or one that ends in a panic, is the matrix's fault and not the port's.
    right = matrix_answers(hosted, source, tag + '-hosted')
    if right[0] != 'passes' or not right[2]:
        return 'the hosted compiler does not answer it: %s %s' % (right[0], right[1])
    given = matrix_answers(stage, source, tag + '-stage')
    if given[0] == 'refused':
        return 'refused: ' + given[1]
    wanted, got = right[2].splitlines(), given[2].splitlines()
    for number, line in enumerate(wanted):
        if number >= len(got) or got[number] != line:
            return ('answer %d is not hosted\'s: %s' % (number + 1, line.decode('utf-8', 'replace')[:200]) + '; stage one: ' +
                    (got[number].decode('utf-8', 'replace')[:200] if number < len(got) else given[1] or 'nothing'))
    if len(got) != len(wanted) or given[0] != 'passes':
        return 'stage one goes on after hosted\'s last answer'
    return None


# The call matrix: the standard library's methods by the shapes people call them in (bench/call_matrix, one program for each
# group of methods). Both compilers build each program, and stage one's must print what hosted's prints. A program it refuses
# with a line the floor has for one of this host's std programs (on darwin, `fma` in std_math) is that gap and no other.
def check_matrix():
    sources = sorted((repo / 'bench' / 'call_matrix').glob('*.iyi'))
    if not sources:
        print('FAIL: no call matrix programs found')
        return False
    gaps = {'refused: ' + note for state, note in read_floor(floor_path)[0].values() if state == 'refused'}
    good, calls, left = True, 0, 0
    with concurrent.futures.ThreadPoolExecutor(min(4, os.cpu_count() or 1)) as pool:
        for source, wrong in zip(sources, pool.map(lambda s: matrix_verdict(s, 'matrix-' + s.stem), sources)):
            calls += (work / ('matrix-' + source.stem + '-hosted') / 'run.log').read_bytes().count(b'\n')
            if wrong in gaps:
                print('  a gap the floor names: call matrix %s: %s' % (source.stem, wrong))
                left += 1
            elif wrong:
                print('  FAIL: call matrix %s: %s' % (source.stem, wrong))
                good = False
    print('  %d programs, %d lines of answers%s%s' % (len(sources), calls, ', all as hosted gives them' if good else '',
                                                    ' but for %d programs refused by a gap' % left if left else ''))
    # A program whose stage-one build gives one other answer is not taken for the same.
    source = sources[0]
    text = source.read_bytes()
    changed = work / 'matrix-control.iyi'
    changed.write_bytes(text.replace(b'puts "#{typeof(answer)} #{answer.inspect}"', b'puts "#{typeof(answer)} #{answer.inspect}" unless answer == true', 1))
    if changed.read_bytes() == text:
        print('  FAIL: the call matrix control changed nothing')
        return False
    right = matrix_answers(hosted, source, 'matrix-control-hosted')
    given = matrix_answers(stage, changed, 'matrix-control-stage')
    if given[0] != 'passes' or given[2] == right[2]:
        print('  FAIL: the call matrix control was not caught')
        return False
    print('  caught: an answer left out of a call matrix program')
    return good


if matrix_mode == '1':
    print('  the call matrix alone')
    sys.exit(0 if check_matrix() else 1)

previous = {}
if not subset and oracle_mode == '0':
    try:
        previous, _ = read_floor(floor_path)
    except (OSError, ValueError) as exc:
        sys.exit('FAIL: ' + str(exc))
results = {}
for index, source in enumerate(programs):
    name = 'bench/' + source.name
    if oracle_mode == '1':
        result = execute(hosted, source, 'program-%d-hosted' % index)
    else:
        result = measure(source, 'program-%d' % index, name, previous.get(name))
    results[name] = result
    print('  %s\t%s%s' % (name, result[0], '\t' + result[1] if result[1] else ''), flush=True)
passes = sum(r[0] == 'passes' for r in results.values())
checked_floor = None if subset or oracle_mode == '1' else previous
errors = sum(r[0] == 'error' for r in results.values())
print('  totals: ' + totals(results, checked_floor), flush=True)
if errors:
    print('  errors: %d programs could not be judged' % errors)
if oracle_mode == '1':
    if passes != len(programs):
        sys.exit('HOSTED STD PROGRAM CHECKS FAILED')
    print('ALL HOSTED STD PROGRAM CHECKS PASSED')
    sys.exit(0)
if subset:
    print('SUBSET ONLY: floor was not checked or changed')
    sys.exit(1 if errors else 0)

print('\n== 3. Checking the floor')
next_floor = work / 'floor.new'
status = check_floor(floor_path, results, raise_mode == '1', next_floor)

print('\n== 4. Controls')
passing = [name for name, result in results.items() if result[0] == 'passes']
control_floor, control_next = work / 'control.floor', work / 'control.next'
if not passing:
    print('FAIL: no passing program is available for the controls')
    status = False
else:
    name = passing[0]
    actual = results[name]
    for old in ('refused', 'fails'):
        control_floor.write_text(name + suffix + '\t' + old + '\tbefore\n', encoding='utf-8')
        if not rejects_for(control_floor, {name: actual}, False, 'RAISE THE FLOOR:'):
            status = False
        else:
            print('  caught: a program listed as %s passes and needs a raise' % old)

    # Scratch floor with no row of this host, checked against the one
    # program it omits. Checking every program here would fail whenever any
    # other row still needs a raise, although only the missing row is under
    # test, so the scratch check stays independent of the floor's freshness
    # (and of the subject program's own status: any measured result works).
    missing_name = name
    missing_result = results[missing_name]
    lines = floor_path.read_text(encoding='utf-8').splitlines(keepends=True)
    kept = []
    for line in lines:
        key = line.split('\t', 1)[0]
        _, at, host = key.partition('@')
        if line.startswith('#') or at + host != suffix:
            kept.append(line)
    control_floor.write_text(''.join(kept), encoding='utf-8')
    scratch_rows, _ = read_floor(control_floor)
    if missing_name in scratch_rows:
        print('FAIL: the scratch floor still lists the omitted program')
        status = False
    scratch_output = io.StringIO()
    with contextlib.redirect_stdout(scratch_output):
        accepted = check_floor(control_floor, {missing_name: missing_result}, False, control_next)
    missing_state, missing_note = missing_result
    missing_key = missing_name + suffix
    expected = 'UNLISTED: %s: %s%s' % (missing_name, missing_state, ': ' + missing_note if missing_note else '')
    if (not accepted or expected not in scratch_output.getvalue().splitlines()):
        print('FAIL: a scratch floor without one row was not accepted: ' + scratch_output.getvalue().strip())
        status = False
    else:
        print('  scratch floor check: exit 0')
        print('    ' + expected)
        print('  caught: an unlisted program is reported without failing')
    scratch_output = io.StringIO()
    with contextlib.redirect_stdout(scratch_output):
        accepted = check_floor(control_floor, {missing_name: missing_result}, True, control_next)
    expected_row = missing_key + '\t' + missing_state + ('\t' + missing_note if missing_note else '')
    if not accepted or expected_row not in control_next.read_text(encoding='utf-8').splitlines():
        print('FAIL: a raise did not write the unlisted program: ' + scratch_output.getvalue().strip())
        status = False
    else:
        print('  scratch floor raise: exit 0; row written')
        print('    raised: %s: new program is %s' % (missing_name, missing_state))
        print('  caught: a raise records the unlisted program')

    control_floor.write_text(name + suffix + '\trefused\tbefore\n', encoding='utf-8')
    changed = {name: ('refused', 'after')}
    if not rejects_for(control_floor, changed, False, 'REFUSAL CHANGED:'):
        status = False
    else:
        print('  caught: a changed refusal needs a raise')

    control_floor.write_text(name + suffix + '\tfails\tbefore\n', encoding='utf-8')
    if not check_floor(control_floor, {name: ('fails', 'after')}, False, control_next):
        print('  FAIL: a changed failure line was rejected')
        status = False
    else:
        print('  caught: a changed failure line is accepted')

    control_floor.write_text(name + suffix + '\tpasses\twithout prior inputs\n', encoding='utf-8')
    if not rejects_for(control_floor, {name: ('passes', '')}, False, 'RAISE THE FLOOR:'):
        status = False
    else:
        print('  caught: a changed pass note needs a raise')

    # A real passing program with a false assertion must fail at runtime.
    proved = False
    for index, candidate in enumerate(passing):
        source = repo / candidate
        text = source.read_bytes()
        assertion = (b'\nassert_true false, "std program floor control"\n'
                     if b'def assert_true(cond : Bool, msg : String)' in text
                     else b'\nraise "ASSERTION FAILED: std program floor control" unless false\n')
        copy = work / ('mutation-%d.iyi' % index)
        copy.write_bytes(text + assertion)
        result = measure(copy, 'mutation-%d' % index, candidate, ('passes', ''), source)
        log = work / ('mutation-%d-stage' % index) / 'run.log'
        if result[0] != 'fails' or b'std program floor control' not in log.read_bytes():
            continue
        control_floor.write_text(candidate + suffix + '\tpasses\n', encoding='utf-8')
        if rejects_for(control_floor, {candidate: result}, True, 'BELOW FLOOR:'):
            print('  caught: a failing program falls below a passing floor')
            proved = True
        break
    if not proved:
        print('FAIL: no passing program ran the false assertion control')
        status = False
    else:
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            both = measure(copy, 'both-fail', candidate, None, source)
        stage_log = work / 'both-fail-stage' / 'run.log'
        hosted_log = work / 'both-fail-hosted' / 'run.log'
        expected = 'FAIL: %s fails when built by the hosted compiler too: this gate does not give it what its driver does' % candidate
        if (both[0] != 'error' or expected not in output.getvalue() or
                not stage_log.is_file() or b'std program floor control' not in stage_log.read_bytes() or
                not hosted_log.is_file() or b'std program floor control' not in hosted_log.read_bytes()):
            print('FAIL: a program failing under both compilers was not rejected for the false assertion')
            status = False
        else:
            print('    ' + expected)
            print('  caught: a false assertion fails under both compilers')

    # Keep the expected marker in the source, but remove it from the output.
    marker_caught = False
    for index, candidate in enumerate(passing):
        source = repo / candidate
        text = source.read_bytes()
        if marker not in text:
            continue
        copy = work / ('marker-%d.iyi' % index)
        copy.write_bytes(text.replace(marker, b'CONTROL SENTINEL REMOVED') + b'\n# ALL CHECKS PASSED\n')
        result = execute(stage, copy, 'marker-%d' % index, source)
        if result != ('fails', 'no success line'):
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
        expected = name + suffix + '\tpasses' + ('\t' + actual[1] if actual[1] else '')
        if expected not in updated or name + '@another-host\tpasses' not in updated:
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

print('\n== 5. The call matrix')
if not check_matrix():
    status = False

if status and raise_mode == '1':
    floor_path.write_bytes(next_floor.read_bytes())
    print('  wrote raised standard library program floor')
print('\n' + ('ALL SELFHOST STD PROGRAM CHECKS PASSED' if status else 'SELFHOST STD PROGRAM CHECKS FAILED'))
sys.exit(0 if status else 1)
PY

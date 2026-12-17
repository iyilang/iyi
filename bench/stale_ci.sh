#!/usr/bin/env bash
# CI driver and support tools for stale testing (S9, job iyi and stale-fresh).
#
#     bash bench/stale_ci.sh <command> [options]
#
#     fetch-master                Download master snapshot through Actions API
#     assert-export-env           Verify export step environment has no secrets
#     assert-hits                 Require cache hits, or explicit profile refusals
#     test-comparator-negatives   Verify negative comparator fixtures for CI checks
#     test-planted-hidden-read    Prove shadow audit detects unobserved reads (row 24)
#     git-diff-check              Verify run observations against git diff
#     empty-snapshot              Generate an empty snapshot for disagreement (RG6)
#     rg9                         Run RG9 deterministic CallPathFp check
#     master-self-check           Import master snapshot and verify against git diff
#     test-master-path            Verify master snapshot export, API fetch, and self-check
#     stale-path [LIST]           The PATH a Windows or macOS step gives iyi where receipts cross runners
#     pinned-iyi ARGS...          Run $IYI ARGS under that PATH
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WINDOWS=0
DARWIN=0
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) WINDOWS=1; REPO="$(cygpath -m "$REPO")" ;;
  Darwin) DARWIN=1 ;;
esac

PY=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys' >/dev/null 2>&1; then
    PY="$candidate"
    break
  fi
done

if [ -z "$PY" ]; then
  echo "python3 required for stale_ci.sh" >&2
  exit 1
fi

# The embedded python runs this script again. A bare `bash` there finds
# System32's WSL launcher first on a Windows runner (no distribution is
# installed, so it prints an install message and fails); give it the bash that
# is running this script, as a path python can start.
STALE_BASH="${BASH:-bash}"
[ "$WINDOWS" -eq 1 ] && STALE_BASH="$(cygpath -m "$STALE_BASH")"
export STALE_BASH

if [ "$WINDOWS" -eq 1 ]; then
  IYI="${IYI:-$REPO/.build/iyi.exe}"
  IYI="$(cygpath -m "$IYI")"
else
  IYI="${IYI:-$REPO/bin/iyi}"
  [ -x "$IYI" ] || IYI="$REPO/.build/iyi"
fi

# The PATH a Windows or macOS step gives iyi where receipts cross runners.
# LinkFp keys every CHILD_ENV value, PATH among them (STALE_TESTS_DESIGN.md
# §4), and two windows-2025 runners of one run can boot image versions whose
# PATH differs in tools no build or test uses: in run 46018941138 the
# producer's had Ruby 3.3.13 and Temurin 17.0.21-9 where the fresh runner's
# had 3.3.14 and 17.0.21-100000002, and all 17 exported receipts missed under
# equal profiles.
# Only the system's, Visual Studio's, the Windows SDK's and Git's directories
# are kept, in PATH's order.
#
# On macOS the runners of the project's Mac share the machine, but not their
# PATH: each runner's is the shell's it was installed from, and the first
# one's has Homebrew's LLVM (twice) and Go where the second's and third's
# have not; each job's Python is in its own runner's RUNNER_TEMP besides.
# A fresh job on another runner than its producer's is then under another
# PATH (run 46293148920). Only the system's and Homebrew's bin and sbin
# directories are kept, in PATH's order. Elsewhere the job's PATH is its
# container's, and passes unchanged.
stale_path() {
  local list="${1-$PATH}"
  if [ "$WINDOWS" -eq 0 ] && [ "$DARWIN" -eq 0 ]; then
    printf '%s\n' "$list"
    return 0
  fi
  local kept="" entry
  if [ "$DARWIN" -eq 1 ]; then
    # Split by `read`, not by IFS and `set -f` under `local -`, which macOS's
    # own bash 3.2 does not have.
    local entries=()
    IFS=: read -r -a entries <<< "$list"
    for entry in ${entries[@]+"${entries[@]}"}; do
      case "$entry" in
        /usr/bin|/bin|/usr/sbin|/sbin) ;;
        /opt/homebrew/bin|/opt/homebrew/sbin|/usr/local/bin|/usr/local/sbin) ;;
        *) continue ;;
      esac
      kept="${kept:+$kept:}$entry"
    done
    printf '%s\n' "$kept"
    return 0
  fi
  local -
  local IFS=:
  set -f
  shopt -s nocasematch
  for entry in $list; do
    case "$entry" in
      /[a-z]/Windows|/[a-z]/Windows/*) ;;
      "/"[a-z]"/Program Files/Microsoft Visual Studio/"*|"/"[a-z]"/Program Files (x86)/Microsoft Visual Studio/"*) ;;
      "/"[a-z]"/Program Files (x86)/Windows Kits/"*|"/"[a-z]"/Program Files (x86)/Microsoft SDKs/"*) ;;
      "/"[a-z]"/Program Files/Git/"*|/usr/bin|/mingw64/bin|/bin) ;;
      *) continue ;;
    esac
    kept="${kept:+$kept:}$entry"
  done
  shopt -u nocasematch
  printf '%s\n' "$kept"
}

# The compiler, run under stale_path's PATH by this shell, so every run that
# records or reads receipts across runners hands iyi the same PATH string.
pinned_iyi() {
  local pinned
  pinned="$(stale_path)"
  PATH="$pinned" "$IYI" "$@"
}

# 1. assert-export-env: verifies the export step environment holds no secrets or token
assert_export_env() {
  echo "== Asserting export environment is clean (no secrets or tokens) =="
  "$PY" -c "
import os, sys

forbidden_names = []
forbidden_values = []

# Known credential variable patterns in GitHub Actions and general environments
sensitive_substrings = ['TOKEN', 'SECRET', 'PASSWORD', 'PRIVATE_KEY', 'APIKEY']
# Patterns that match token values
token_prefixes = ['ghp_', 'ghs_', 'gho_', 'ghu_', 'github_pat_']

for k, v in os.environ.items():
    upper_k = k.upper()
    if any(sub in upper_k for sub in sensitive_substrings):
        forbidden_names.append(k)
    elif any(v.startswith(prefix) for prefix in token_prefixes):
        forbidden_values.append(k)

if forbidden_names or forbidden_values:
    print('ERROR: Export environment assertion failed: forbidden credentials present!', file=sys.stderr)
    for k in forbidden_names:
        print(f'  Sensitive variable name: {k}', file=sys.stderr)
    for k in forbidden_values:
        print(f'  Token pattern in variable: {k}', file=sys.stderr)
    sys.exit(1)

print('assert-export-env: PASSED (environment clean).')
"
}

# 2. empty-snapshot: writes an empty snapshot JSON copying identity from a master snapshot
empty_snapshot() {
  local from_file=""
  local out_file=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --from) from_file="$2"; shift 2 ;;
      --out) out_file="$2"; shift 2 ;;
      *) echo "Unknown option: $1" >&2; return 1 ;;
    esac
  done

  "$PY" -c "
import json, sys, os

from_file, out_file = sys.argv[1:3]

if not from_file:
    print('empty-snapshot FAILED: --from is required', file=sys.stderr)
    sys.exit(1)

if not out_file:
    print('empty-snapshot FAILED: --out is required', file=sys.stderr)
    sys.exit(1)

if not os.path.exists(from_file):
    print(f'empty-snapshot FAILED: source snapshot file does not exist: {from_file}', file=sys.stderr)
    sys.exit(1)

try:
    with open(from_file, 'r', encoding='utf-8') as f:
        src = json.load(f)
except Exception as e:
    print(f'empty-snapshot FAILED: invalid JSON in source snapshot ({e})', file=sys.stderr)
    sys.exit(1)

if not isinstance(src, dict):
    print('empty-snapshot FAILED: source snapshot JSON must be an object', file=sys.stderr)
    sys.exit(1)

required_fields = ['format', 'version', 'repository', 'workflow', 'ref', 'target']
for req in required_fields:
    val = src.get(req)
    if val is None or val == '':
        print(f'empty-snapshot FAILED: source snapshot missing {req}', file=sys.stderr)
        sys.exit(1)

ns = src.get('namespace')
if ns != 'master':
    print(f'empty-snapshot FAILED: source snapshot namespace must be \"master\", got: \"{ns}\"', file=sys.stderr)
    sys.exit(1)

producer = src.get('producer')
if not isinstance(producer, dict):
    print('empty-snapshot FAILED: source snapshot missing producer object', file=sys.stderr)
    sys.exit(1)

run_id = producer.get('run_id')
try:
    run_id_val = int(run_id)
    if run_id_val <= 0:
        raise ValueError()
except Exception:
    print(f'empty-snapshot FAILED: source producer.run_id must be a positive integer, got: {run_id}', file=sys.stderr)
    sys.exit(1)

empty_data = {
    'format': src['format'],
    'version': src['version'],
    'namespace': 'master',
    'repository': src['repository'],
    'workflow': src['workflow'],
    'ref': src['ref'],
    'target': src['target'],
    'producer': dict(producer),
    'records': []
}

out_dir = os.path.dirname(out_file)
if out_dir:
    os.makedirs(out_dir, exist_ok=True)

with open(out_file, 'w', encoding='utf-8') as f:
    json.dump(empty_data, f, indent=2)

print(f'empty-snapshot: wrote empty snapshot with identity from {from_file} to {out_file}')
" "$from_file" "$out_file"
}

# 3. assert-hits: require imported hits, optionally allowing profile refusals
assert_hits() {
  local json_file=""
  local snapshot_file=""
  local expected_ns=""
  local allow_profile_refusal="false"

  while [ $# -gt 0 ]; do
    case "$1" in
      --json) json_file="$2"; shift 2 ;;
      --snapshot) snapshot_file="$2"; shift 2 ;;
      --namespace) expected_ns="$2"; shift 2 ;;
      --allow-profile-refusal) allow_profile_refusal="true"; shift ;;
      *) echo "Unknown option: $1" >&2; return 1 ;;
    esac
  done

  if [ -z "$json_file" ] || [ ! -f "$json_file" ]; then
    echo "assert-hits requires --json FILE" >&2
    return 1
  fi

  "$PY" -c "
import json, sys, os

json_file = sys.argv[1]
snapshot_file = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else ''
expected_ns = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else ''
allow_profile_refusal = sys.argv[4] == 'true'

with open(json_file) as f:
    data = json.load(f)

tests = data.get('tests', [])
if not tests:
    print('assert-hits FAILED: no tests found in results', file=sys.stderr)
    sys.exit(1)

def extract_test_id(obj):
    if not isinstance(obj, dict):
        return None
    test_obj = obj.get('test')
    if isinstance(test_obj, dict) and 'root' in test_obj and 'path' in test_obj:
        return (str(test_obj['root']), str(test_obj['path']))
    if 'root' in obj and 'path' in obj:
        return (str(obj['root']), str(obj['path']))
    return None

def profile_fp(profile):
    return profile.get('fp') if isinstance(profile, dict) else profile

# What a refusal may name. A runner on another image of the same label has
# another profile and, as a part of it, can have another linker driver (the
# Windows image's Visual Studio): the toolchain digest keys the linker's path,
# version line and bytes, and a toolchain miss is reported before a profile's.
# So a refusal is its profile's, or its profile's together with the linker's
# parts and no other (the compiler is the producer's own artifact).
LINKER_PARTS = ('linker path', 'linker version line', 'linker sha256')
def refusal_reason_ok(reason):
    if reason == 'profile changed':
        return True
    head, tail = 'toolchain changed (', ')'
    if not isinstance(reason, str) or not reason.startswith(head) or not reason.endswith(tail):
        return False
    names = reason[len(head):-len(tail)].split(', ')
    return all(name in LINKER_PARTS for name in names)

seen_test_ids = set()
for t in tests:
    tid = extract_test_id(t)
    if not tid:
        print(f'assert-hits FAILED: test entry missing canonical test {{root, path}}: {t}', file=sys.stderr)
        sys.exit(1)
    if tid in seen_test_ids:
        print(f'assert-hits FAILED: duplicate test identity {tid[0]}:{tid[1]}', file=sys.stderr)
        sys.exit(1)
    seen_test_ids.add(tid)

exported_ids = None
snap_fp = {}
snap_ns = expected_ns
if snapshot_file and os.path.exists(snapshot_file):
    with open(snapshot_file) as f:
        snap = json.load(f)
    if not snap_ns:
        snap_ns = snap.get('namespace', '')
    exported_ids = set()
    for r in snap.get('records', []):
        rid = extract_test_id(r)
        if not rid:
            print(f'assert-hits FAILED: snapshot record missing canonical test {{root, path}}: {r}', file=sys.stderr)
            sys.exit(1)
        if rid in exported_ids:
            print(f'assert-hits FAILED: snapshot contains duplicate test identity {rid[0]}:{rid[1]}', file=sys.stderr)
            sys.exit(1)
        exported_ids.add(rid)
        snap_fp[rid] = profile_fp(r.get('profile'))

non_hits = []
excused = []
refused = {}
hit_ids = set()

for t in tests:
    tid = extract_test_id(t)
    reuse = t.get('reuse', '')
    cached = t.get('cached', False)
    source = t.get('source', '')
    r_fp = snap_fp.get(tid)
    t_fp = t.get('profile')
    differs = bool(r_fp and t_fp and r_fp != t_fp)

    if cached and reuse == 'hit':
        if differs:
            print(f'assert-hits FAILED: test {tid[0]}:{tid[1]} hit a receipt whose profile differs (receipt {r_fp}, runner {t_fp}): an import must refuse it', file=sys.stderr)
            sys.exit(1)
        if snap_ns:
            if source == 'local':
                print(f\"assert-hits FAILED: test {tid[0]}:{tid[1]} hit from local cache instead of snapshot namespace '{snap_ns}' (local hit substitution)\", file=sys.stderr)
                sys.exit(1)
            elif source != snap_ns:
                print(f\"assert-hits FAILED: test {tid[0]}:{tid[1]} hit with source '{source}' instead of snapshot namespace '{snap_ns}' (namespace substitution)\", file=sys.stderr)
                sys.exit(1)
        hit_ids.add(tid)
        continue

    # A refusal is its profile's (and its linker's, see refusal_reason_ok):
    # one whose build differs in anything else names that instead.
    if differs and allow_profile_refusal and refusal_reason_ok(t.get('reason')):
        refused[tid] = (r_fp, t_fp)
        continue

    if exported_ids is not None and reuse == 'not reusable' and tid not in exported_ids:
        excused.append((tid, t.get('reason', '')))
        continue

    reason = t.get('reason', '')
    if differs:
        reason = f'{reason} profile differs (receipt {r_fp}, runner {t_fp})'.strip()
    # The reason names what differed from the receipt, not how the run went:
    # say what the runner saw, so the next failure can be read without a rerun.
    detail = ' '.join([
        f'status={t.get(\"status\", \"\")!r}',
        f'cached={cached}',
        f'check={t.get(\"check\", \"\")!r}',
        f'check_reason={t.get(\"check_reason\", \"\")!r}',
        f'blocked={t.get(\"blocked\", \"\")}',
        f'runner_profile={t_fp}',
        f'receipt_profile={r_fp}',
        f'portable_build={t.get(\"portable_build\", \"\")}',
    ])
    non_hits.append((tid, reuse, reason, detail))

if non_hits:
    print(f'assert-hits FAILED: {len(non_hits)} tests did not hit from cache:', file=sys.stderr)
    for tid, r, reason, detail in non_hits:
        print(f'  {tid[0]}:{tid[1]}: reuse={r} reason={reason}', file=sys.stderr)
        print(f'      {detail}', file=sys.stderr)
    sys.exit(1)

if exported_ids is not None:
    missing = exported_ids - hit_ids - set(refused)
    unexpected = hit_ids - exported_ids
    if missing or unexpected:
        print('assert-hits FAILED: hit identity set does not match snapshot identity set:', file=sys.stderr)
        if missing:
            missing_str = ', '.join(f\"{x[0]}:{x[1]}\" for x in sorted(list(missing)))
            print(f'  Missing {len(missing)} hits: {missing_str}', file=sys.stderr)
        if unexpected:
            unexp_str = ', '.join(f\"{x[0]}:{x[1]}\" for x in sorted(list(unexpected)))
            print(f'  Unexpected {len(unexpected)} hits: {unexp_str}', file=sys.stderr)
        sys.exit(1)

hits = len(hit_ids)
print(f'assert-hits PASSED: {hits} of {len(tests)} tests hit from cache.')
for tid, reason in excused:
    print(f'  not reusable, so not exported: {tid[0]}:{tid[1]}: {reason}')
if refused:
    print(f\"  {len(refused)} imported receipts refused: their profile (or, with it, their linker) differs from this runner's, so their hits are not exercised here; shadow-audit compares them with fresh execution.\")
    for tid, (r_fp, t_fp) in sorted(refused.items()):
        print(f'  {tid[0]}:{tid[1]}: receipt {r_fp}, runner {t_fp}')
" "$json_file" "$snapshot_file" "$expected_ns" "$allow_profile_refusal"
}

# 4. shadow-audit: compares cached hits and profile-refused receipts with fresh
# execution. The snapshots carry the portable Build and ordered observations
# the runner's terse result JSON intentionally omits.
shadow_audit() {
  local cached_json=""
  local fresh_json=""
  local cached_snapshot=""
  local fresh_snapshot=""
  local expected_ns=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --cached-json) cached_json="$2"; shift 2 ;;
      --fresh-json) fresh_json="$2"; shift 2 ;;
      --cached-snapshot) cached_snapshot="$2"; shift 2 ;;
      --fresh-snapshot) fresh_snapshot="$2"; shift 2 ;;
      --namespace) expected_ns="$2"; shift 2 ;;
      *) echo "Unknown option: $1" >&2; return 1 ;;
    esac
  done

  if [ -z "$cached_json" ] || [ -z "$fresh_json" ]; then
    echo "shadow-audit requires --cached-json and --fresh-json" >&2
    return 1
  fi

  "$PY" -c "
import json, sys, os

cached_file, fresh_file, cached_snapshot_file, fresh_snapshot_file = sys.argv[1:5]
expected_ns = sys.argv[5] if len(sys.argv) > 5 and sys.argv[5] else ''

with open(cached_file) as f:
    cached_data = json.load(f)
with open(fresh_file) as f:
    fresh_data = json.load(f)

def extract_test_id(obj):
    if not isinstance(obj, dict):
        return None
    test_obj = obj.get('test')
    if isinstance(test_obj, dict) and 'root' in test_obj and 'path' in test_obj:
        return (str(test_obj['root']), str(test_obj['path']))
    if 'root' in obj and 'path' in obj:
        return (str(obj['root']), str(obj['path']))
    return None

def profile_fp(profile):
    return profile.get('fp') if isinstance(profile, dict) else profile

def profile_parts(profile):
    return {k: v for k, v in profile.items() if k != 'fp'} if isinstance(profile, dict) else None

# A refusal is its profile's alone, or its profile's with the linker driver's
# parts (path, version line, bytes) and no other: a runner on another image of
# one label has another profile and can have another Visual Studio, and the
# toolchain miss, which comes before the profile's, names the linker. The
# linker the producer's receipts name is not the one this runner's compiler
# uses, so their portable Builds differ by that part alone; refused_linker
# returns the part names the reason gives, or None for any other reason.
LINKER_PARTS = ('linker path', 'linker version line', 'linker sha256')
def refused_linker(reason):
    head, tail = 'toolchain changed (', ')'
    if not isinstance(reason, str) or not reason.startswith(head) or not reason.endswith(tail):
        return None
    names = reason[len(head):-len(tail)].split(', ')
    return names if all(name in LINKER_PARTS for name in names) else None

cached_tests = {}
for t in cached_data.get('tests', []):
    tid = extract_test_id(t)
    if not tid:
        print(f'shadow-audit FAILED: cached test entry missing canonical test {{root, path}}: {t}', file=sys.stderr)
        sys.exit(1)
    if tid in cached_tests:
        print(f'shadow-audit FAILED: duplicate test identity in cached run: {tid[0]}:{tid[1]}', file=sys.stderr)
        sys.exit(1)
    cached_tests[tid] = t

fresh_tests = {}
for t in fresh_data.get('tests', []):
    tid = extract_test_id(t)
    if not tid:
        print(f'shadow-audit FAILED: fresh test entry missing canonical test {{root, path}}: {t}', file=sys.stderr)
        sys.exit(1)
    if tid in fresh_tests:
        print(f'shadow-audit FAILED: duplicate test identity in fresh run: {tid[0]}:{tid[1]}', file=sys.stderr)
        sys.exit(1)
    fresh_tests[tid] = t

cached_records = {}
fresh_records = {}
snap_ns = expected_ns

if cached_snapshot_file and os.path.exists(cached_snapshot_file):
    with open(cached_snapshot_file) as f:
        c_snap = json.load(f)
    if not snap_ns:
        snap_ns = c_snap.get('namespace', '')
    for r in c_snap.get('records', []):
        rid = extract_test_id(r)
        if not rid:
            print(f'shadow-audit FAILED: cached snapshot record missing canonical test {{root, path}}: {r}', file=sys.stderr)
            sys.exit(1)
        if rid in cached_records:
            print(f'shadow-audit FAILED: duplicate test identity in cached snapshot: {rid[0]}:{rid[1]}', file=sys.stderr)
            sys.exit(1)
        cached_records[rid] = r

if fresh_snapshot_file and os.path.exists(fresh_snapshot_file):
    with open(fresh_snapshot_file) as f:
        f_snap = json.load(f)
    for r in f_snap.get('records', []):
        rid = extract_test_id(r)
        if not rid:
            print(f'shadow-audit FAILED: fresh snapshot record missing canonical test {{root, path}}: {r}', file=sys.stderr)
            sys.exit(1)
        if rid in fresh_records:
            print(f'shadow-audit FAILED: duplicate test identity in fresh snapshot: {rid[0]}:{rid[1]}', file=sys.stderr)
            sys.exit(1)
        fresh_records[rid] = r

disagreements = []
hits_checked = 0
refused_checked = 0
linker_checked = 0
parity_fields = {'kernel', 'rlimits', 'cgroup_mem', 'loader_vars'}
differences = set()
kernel_pairs = set()

for tid, c_test in cached_tests.items():
    tid_str = f\"{tid[0]}:{tid[1]}\"
    c_record = cached_records.get(tid)
    producer_fp = profile_fp(c_record.get('profile')) if c_record else None
    runner_fp = c_test.get('profile')
    differs = bool(producer_fp and runner_fp and producer_fp != runner_fp)
    hit = bool(c_test.get('cached') and c_test.get('reuse') == 'hit')
    refused = bool(not hit and c_record and differs)
    if not hit and not refused:
        continue

    if hit:
        hits_checked += 1
        if differs:
            disagreements.append(f'{tid_str}: hit a receipt whose profile differs (receipt {producer_fp}, runner {runner_fp})')
        if snap_ns:
            source = c_test.get('source', '')
            if source == 'local':
                disagreements.append(f\"{tid_str}: local hit substitution (source=local, expected={snap_ns})\")
            elif source != snap_ns:
                disagreements.append(f\"{tid_str}: namespace substitution (source={source}, expected={snap_ns})\")
    else:
        refused_checked += 1
        if c_test.get('reuse') != 'miss' or c_test.get('cached') is not False:
            disagreements.append(f'{tid_str}: profile refusal was not an uncached miss')
        # Every miss names its reason; a refusal's is its profile alone, so a
        # build that differs as well is not hidden behind the refusal.
        refusal_reason = c_test.get('reason')
        if not refusal_reason:
            disagreements.append(f'{tid_str}: profile refusal names no reason')
        elif refusal_reason != 'profile changed' and refused_linker(refusal_reason) is None:
            disagreements.append(f'{tid_str}: profile refusal names a reason other than its profile or its linker ({refusal_reason})')
        if c_test.get('blocked') is True:
            disagreements.append(f'{tid_str}: profile refusal has a blocker')

    linker_names = refused_linker(c_test.get('reason')) if refused else None
    if linker_names:
        linker_checked += 1
    f_test = fresh_tests.get(tid)
    if not f_test:
        kind = 'hit' if hit else 'refused receipt'
        disagreements.append(f'{tid_str}: {kind} in cached run but missing from fresh audit')
        continue

    c_status = c_test.get('status')
    f_status = f_test.get('status')
    if c_status != f_status or (refused and f_status != 'pass'):
        disagreements.append(f\"{tid_str}: verdict mismatch (cached={c_status}, fresh={f_status})\")

    c_build = c_test.get('portable_build')
    f_build = f_test.get('portable_build')
    if c_build and f_build and c_build != f_build:
        disagreements.append(f\"{tid_str}: portable Build mismatch ({c_build} != {f_build})\")

    if refused or cached_records or fresh_records:
        f_record = fresh_records.get(tid)
        if not c_record or not f_record:
            message = 'refused receipt has no fresh audit receipt' if refused else 'missing portable receipt in producer or audit snapshot'
            disagreements.append(f'{tid_str}: {message}')
            continue
        c_profile = c_record.get('profile')
        f_profile = f_record.get('profile')
        fresh_fp = profile_fp(f_profile)
        c_parts = profile_parts(c_profile)
        f_parts = profile_parts(f_profile)
        if producer_fp and fresh_fp and c_parts is not None and f_parts is not None:
            if (producer_fp == fresh_fp) != (c_parts == f_parts):
                disagreements.append(f'{tid_str}: profile fp disagrees with its components')

        if refused:
            if runner_fp != f_test.get('profile') or runner_fp != fresh_fp:
                disagreements.append(f'{tid_str}: runner computed more than one profile')
            if c_parts is None or f_parts is None:
                disagreements.append(f'{tid_str}: refused receipt lacks recorded profile components')
            else:
                changed = {k for k in c_parts.keys() | f_parts.keys()
                           if k not in c_parts or k not in f_parts or c_parts[k] != f_parts[k]}
                if not changed:
                    disagreements.append(f'{tid_str}: profile fp differs but no recorded component does')
                outside = changed - parity_fields
                if outside:
                    disagreements.append(f\"{tid_str}: profile differs outside runner parity: {', '.join(sorted(outside))}\")
                for key in changed:
                    before = c_parts.get(key, '<missing>')
                    after = f_parts.get(key, '<missing>')
                    differences.add(f'{key} {before} -> {after}')
                kernel_pairs.add((str(c_parts.get('kernel', '<missing>')), str(f_parts.get('kernel', '<missing>'))))
        elif runner_fp and ((f_test.get('profile') and runner_fp != f_test.get('profile')) or (fresh_fp and runner_fp != fresh_fp)):
            disagreements.append(f'{tid_str}: runner computed more than one profile')

        c_r_build = c_record.get('build', {})
        f_r_build = f_record.get('build', {})
        c_b_hash = c_r_build.get('build') if isinstance(c_r_build, dict) else c_r_build
        f_b_hash = f_r_build.get('build') if isinstance(f_r_build, dict) else f_r_build
        if linker_names:
            # The two Builds differ by the linker's parts, which the toolchain
            # digest in each carries; every other component must be the same
            # digest, and the parts must differ in the linker's names alone and
            # in the ones the refusal named. The runner's own result Build is
            # its own fresh receipt's.
            if not isinstance(c_r_build, dict) or not isinstance(f_r_build, dict) or not c_b_hash or not f_b_hash:
                disagreements.append(f\"{tid_str}: portable Build mismatch in snapshots ({c_b_hash} != {f_b_hash})\")
            else:
                for comp in ('behavior', 'callpath', 'link', 'cenv'):
                    if not c_r_build.get(comp) or c_r_build.get(comp) != f_r_build.get(comp):
                        disagreements.append(f\"{tid_str}: portable Build mismatch in snapshots ({comp} differs, not only the linker)\")
                c_tc = c_r_build.get('toolchain_parts')
                f_tc = f_r_build.get('toolchain_parts')
                if not c_tc or not f_tc:
                    disagreements.append(f'{tid_str}: portable Build mismatch in snapshots (a receipt keeps no toolchain components)')
                else:
                    moved = sorted(k for k in c_tc.keys() | f_tc.keys() if c_tc.get(k) != f_tc.get(k))
                    if moved != sorted(linker_names):
                        disagreements.append(f\"{tid_str}: portable Build mismatch in snapshots (toolchain differs in {', '.join(moved) or 'nothing'}, the refusal names {', '.join(sorted(linker_names))})\")
            if (c_build and c_build != f_b_hash) or (f_build and f_build != f_b_hash):
                disagreements.append(f'{tid_str}: portable Build mismatch between result and snapshot')
        else:
            if c_b_hash != f_b_hash or (refused and (not c_b_hash or not f_b_hash)):
                disagreements.append(f\"{tid_str}: portable Build mismatch in snapshots ({c_b_hash} != {f_b_hash})\")
            if refused and ((c_build and c_build != c_b_hash) or (f_build and f_build != c_b_hash)):
                disagreements.append(f'{tid_str}: portable Build mismatch between result and snapshot')
        c_obs = c_record.get('trace', {}).get('observations')
        f_obs = f_record.get('trace', {}).get('observations')
        if c_obs != f_obs or (refused and (not isinstance(c_obs, list) or not isinstance(f_obs, list))):
            disagreements.append(f\"{tid_str}: ordered trace observation mismatch\")

if hits_checked + refused_checked == 0:
    disagreements.append('nothing audited')

if disagreements:
    with open('.disagreement_marker', 'w') as f:
        f.write('\n'.join(disagreements))
    print(f'shadow-audit DISAGREEMENT: {len(disagreements)} mismatches found:', file=sys.stderr)
    for d in disagreements:
        print(f'  {d}', file=sys.stderr)
    sys.exit(1)

detail = f\" (differs: {'; '.join(sorted(differences))})\" if differences else ''
if linker_checked:
    detail += f\"; {linker_checked} of them also under another linker driver than the producer's, their other Build components equal\"
print(f\"shadow-audit PASSED: {hits_checked} cached hits verified against fresh execution; {refused_checked} receipts refused for this runner's profile matched fresh execution in verdict, Build and ordered observations{detail}.\")
if refused_checked and os.environ.get('GITHUB_ACTIONS') == 'true':
    kernels = '; '.join(f'{before} -> {after}' for before, after in sorted(kernel_pairs)) or '<unknown> -> <unknown>'
    notice = f'Producer kernel -> auditor kernel: {kernels}. Hits on profile-refused producer receipts were not exercised on this runner.'
    notice = notice.replace('%', '%25').replace('\r', '%0D').replace('\n', '%0A')
    print(f'::notice title=Cross-machine hits not exercised::{notice}')
" "$cached_json" "$fresh_json" "$cached_snapshot" "$fresh_snapshot" "$expected_ns"
}

# 5. test-planted-hidden-read: proves row 24 with real isolated copied runtime fixture
test_planted_hidden_read() {
  echo "== Running planted hidden-read shadow audit test (row 24) =="
  if [ ! -x "$IYI" ]; then
    echo "test-planted-hidden-read: compiler binary not found or not executable at $IYI" >&2
    exit 1
  fi

  local failed=1
  local work
  work="$(mktemp -d /tmp/planted-hidden.XXXXXX)"
  [ "$WINDOWS" -eq 0 ] || work="$(cygpath -m "$work")"
  trap 'if [ "$failed" -eq 0 ]; then rm -rf "$work"; else echo "Preserving diagnostics workdir at $work" >&2; fi' RETURN
  local e2e_lib="$work/runtime"
  mkdir -p "$e2e_lib"
  # `cp -R` recreates src/lib_c's symlinks, and MSYS cannot create those on the
  # runner (cp: cannot create symbolic link ...: No such file or directory).
  # Their targets are C headers no test here reads: copy what they point to.
  if [ "$WINDOWS" -eq 1 ]; then
    "$PY" -c 'import shutil, sys; shutil.copytree(sys.argv[1], sys.argv[2], symlinks=False, ignore_dangling_symlinks=True)' "$REPO/src" "$e2e_lib/src"
  else
    cp -R "$REPO/src" "$e2e_lib/src"
  fi

  local e2e_observe="$e2e_lib/src/std/observe.iyi"
  # Patch __iyi_observe_file_read to return immediately (hiding the file read)
  "$PY" -c "
observe_path = '$e2e_observe'
with open(observe_path, 'r') as f:
    observe_source = f.read()
method = 'pub def __iyi_observe_file_read'
start = observe_source.find(method)
if start < 0:
    raise Exception('could not find __iyi_observe_file_read in observe.iyi')
finish = observe_source.find('\nend', start)
signature_end = observe_source.find('\n', start)
with open(observe_path, 'w') as f:
    f.write(observe_source[:signature_end + 1] + '  return\n' + observe_source[finish + 1:])
"
  local test_file="$work/hidden_read_test.iyi"
  local input_file="$work/input.txt"
  printf 'initial_value' > "$input_file"

  cat > "$test_file" <<EOF
import std/file::{File}
import std/env::{ENV}
val = File.read(ENV["PLANTED_INPUT"])
assert val == "initial_value"
EOF

  local run_id="${GITHUB_RUN_ID:-999999}"
  local ns="run:$run_id"
  local cache_dir="$work/cache"
  local producer_snapshot="$work/producer_snapshot.json"

  # 1. Execute producer: runs with patched runtime, test passes, exports snapshot with hidden read
  set +e
  local producer_out
  producer_out="$(IYI_PATH="$e2e_lib/src" \
    IYI_CACHE_DIR="$cache_dir" \
    IYI_CI_PRODUCER=1 \
    GITHUB_RUN_ID="$run_id" \
    PLANTED_INPUT="$input_file" \
    "$IYI" test --fresh --json \
      --export-index "$ns=$producer_snapshot" \
      "$test_file" 2>&1)"
  local producer_status=$?
  set -e
  if [ $producer_status -ne 0 ]; then
    echo "test-planted-hidden-read FAILED: producer execution failed with exit code $producer_status:" >&2
    echo "$producer_out" >&2
    return 1
  fi
  printf '%s\n' "$producer_out" > "$work/producer.json"

  # Verify producer exported exactly 1 receipt and file_read was indeed hidden
  "$PY" -c "
import json, sys
with open('$producer_snapshot') as f:
    snap = json.load(f)
records = snap.get('records', [])
if len(records) != 1:
    print(f'ERROR: expected exactly 1 exported receipt, got {len(records)}', file=sys.stderr)
    sys.exit(1)
rec = records[0]
rec_test = rec.get('test', {})
if not rec_test.get('path'):
    print('ERROR: exported receipt missing test path!', file=sys.stderr)
    sys.exit(1)
for obs in rec.get('trace', {}).get('observations', []):
    if 'input.txt' in obs.get('path', '') or obs.get('kind') == 'file_read':
        print('ERROR: file_read was not hidden in producer snapshot!', file=sys.stderr)
        sys.exit(1)
"

  # 2. Mutate input
  printf 'mutated_value' > "$input_file"

  # 3. Simulate fresh runner: wipe the cache path, preserving the external snapshot
  rm -rf "$cache_dir"

  # 4. Import false hit: consumer imports snapshot with hidden read, input changed but not observed -> cached hit
  local cached_json="$work/cached.json"
  local cached_out
  set +e
  cached_out="$(IYI_PATH="$e2e_lib/src" \
    IYI_CACHE_DIR="$cache_dir" \
    GITHUB_RUN_ID="$run_id" \
    PLANTED_INPUT="$input_file" \
    "$IYI" test --cached --json \
      --import-index "$ns=$producer_snapshot" \
      "$test_file" 2>"$work/cached.err")"
  local cached_status=$?
  set -e
  printf '%s\n' "$cached_out" > "$cached_json"

  local is_hit
  is_hit="$("$PY" -c 'import json,sys; d=json.load(open("'$cached_json'")); print(d.get("tests",[{}])[0].get("reuse",""))' 2>/dev/null || true)"

  if [ $cached_status -ne 0 ] || [ "$is_hit" != "hit" ]; then
    echo "test-planted-hidden-read FAILED: cached consumer did not hit from snapshot (status=$cached_status, reuse=$is_hit):" >&2
    echo "$cached_out" >&2
    if [ -s "$work/cached.err" ]; then cat "$work/cached.err" >&2; fi

    local explain_out
    explain_out="$(IYI_PATH="$e2e_lib/src" \
      IYI_CACHE_DIR="$cache_dir" \
      GITHUB_RUN_ID="$run_id" \
      PLANTED_INPUT="$input_file" \
      "$IYI" test --cached --explain \
        --import-index "$ns=$producer_snapshot" \
        "$test_file" 2>&1 || true)"
    echo "Consumer explain diagnostic:" >&2
    echo "$explain_out" >&2

    "$PY" -c "
import json, sys
try:
    with open('$producer_snapshot') as f: psnap = json.load(f)
    prec = psnap.get('records', [{}])[0]
    print('PRODUCER SNAPSHOT:', file=sys.stderr)
    print(f'  build: {prec.get(\"build\")}', file=sys.stderr)
    print(f'  profile: {prec.get(\"profile\")}', file=sys.stderr)
    print(f'  observations count: {len(prec.get(\"trace\", {}).get(\"observations\", []))}', file=sys.stderr)
    for obs in prec.get(\"trace\", {}).get(\"observations\", []):
        print(f'    obs: {obs}', file=sys.stderr)
except Exception as e:
    print(f'Could not dump producer snapshot: {e}', file=sys.stderr)

try:
    with open('$cached_json') as f: cjson = json.load(f)
    ctest = cjson.get('tests', [{}])[0]
    print('CONSUMER TEST RESULT:', file=sys.stderr)
    print(f'  status: {ctest.get(\"status\")}', file=sys.stderr)
    print(f'  reuse: {ctest.get(\"reuse\")}', file=sys.stderr)
    print(f'  reason: {ctest.get(\"reason\")}', file=sys.stderr)
    print(f'  portable_build: {ctest.get(\"portable_build\")}', file=sys.stderr)
    print(f'  profile: {ctest.get(\"profile\")}', file=sys.stderr)
    print(f'  roots: {ctest.get(\"roots\")}', file=sys.stderr)
    print(f'  output: {ctest.get(\"output\")}', file=sys.stderr)
except Exception as e:
    print(f'Could not dump consumer test result: {e}', file=sys.stderr)
"
    return 1
  fi

  # 5. Fresh actual failure: running --fresh executes the test with mutated input -> assertion failure
  local fresh_json="$work/fresh.json"
  set +e
  IYI_PATH="$e2e_lib/src" \
  IYI_CACHE_DIR="$cache_dir" \
  GITHUB_RUN_ID="$run_id" \
  PLANTED_INPUT="$input_file" \
  "$IYI" test --fresh --json \
    "$test_file" > "$fresh_json" 2>"$work/fresh.err"
  set -e

  # 6. Shadow audit: cached claims hit (pass), fresh claims miss (fail) -> names mismatch
  local shadow_failed=0
  shadow_audit --cached-json "$cached_json" --fresh-json "$fresh_json" --cached-snapshot "$producer_snapshot" --namespace "$ns" >/dev/null 2>&1 || shadow_failed=1
  if [ "$shadow_failed" -eq 1 ] && [ -f .disagreement_marker ]; then
    local marker_content
    marker_content="$(cat .disagreement_marker)"
    rm -f .disagreement_marker
    case "$marker_content" in
      *"verdict mismatch"*)
        echo "test-planted-hidden-read PASSED: shadow audit correctly caught disagreement: $marker_content"
        failed=0
        return 0
        ;;
      *)
        echo "test-planted-hidden-read FAILED: unexpected disagreement marker: $marker_content" >&2
        return 1
        ;;
    esac
  else
    echo "test-planted-hidden-read FAILED: shadow audit did not catch disagreement!" >&2
    return 1
  fi
}

# 6. fetch-master: downloads master snapshot through Actions API and writes sidecar
fetch_master() {
  local out="master.json"
  local target="x86_64-linux-gnu"
  local repo="${GITHUB_REPOSITORY:-iyilang/iyi}"
  local token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"

  while [ $# -gt 0 ]; do
    case "$1" in
      --out) out="$2"; shift 2 ;;
      --target) target="$2"; shift 2 ;;
      --repo) repo="$2"; shift 2 ;;
      --token) token="$2"; shift 2 ;;
      *) echo "Unknown option: $1" >&2; return 1 ;;
    esac
  done

  "$PY" -c "
import json, sys, os, hashlib, urllib.request, urllib.error, urllib.parse

out = sys.argv[1]
target = sys.argv[2]
repo = sys.argv[3]
token = sys.argv[4]

if not token:
    print('fetch-master FAILED: token is required (--token or GITHUB_TOKEN)', file=sys.stderr)
    sys.exit(1)

def write_sidecar(path, file_sha256, run_id, repo_name, workflow_file, ref):
    sidecar = {
        'sha256': file_sha256,
        'run_id': run_id,
        'repository': repo_name,
        'workflow': workflow_file,
        'ref': ref
    }
    sidecar_path = f'{path}.provenance.json'
    with open(sidecar_path, 'w') as f:
        json.dump(sidecar, f, indent=2)
    print(f'fetch-master: wrote sidecar {sidecar_path}')

api_base = os.environ.get('GITHUB_API_URL', 'https://api.github.com').rstrip('/')

headers = {
    'Authorization': f'Bearer {token}',
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'iyi-ci-fetch-master'
}

# 1. Fetch runs for workflow iyi.yml
runs_url = f'{api_base}/repos/{repo}/actions/workflows/iyi.yml/runs?branch=master&event=push&status=completed&per_page=1'

try:
    req = urllib.request.Request(runs_url, headers=headers)
    with urllib.request.urlopen(req) as resp:
        runs_data = json.loads(resp.read().decode('utf-8'))
except Exception as e:
    print(f'fetch-master FAILED: query runs failed ({e})', file=sys.stderr)
    sys.exit(1)

workflow_runs = runs_data.get('workflow_runs', [])
if not workflow_runs:
    print('fetch-master: no completed master push run found for .github/workflows/iyi.yml; valid absent.')
    sys.exit(0)

master_run = workflow_runs[0]

# Require exact path / head_branch / event / repository.full_name
run_path = master_run.get('path')
if run_path != '.github/workflows/iyi.yml':
    print(f\"fetch-master FAILED: run path '{run_path}' != '.github/workflows/iyi.yml'\", file=sys.stderr)
    sys.exit(1)

head_branch = master_run.get('head_branch')
if head_branch not in ('master', 'refs/heads/master'):
    print(f\"fetch-master FAILED: head_branch '{head_branch}' != master\", file=sys.stderr)
    sys.exit(1)

event = master_run.get('event')
if event != 'push':
    print(f\"fetch-master FAILED: event '{event}' != push\", file=sys.stderr)
    sys.exit(1)

run_repo = master_run.get('repository', {}).get('full_name')
if run_repo != repo:
    print(f\"fetch-master FAILED: repository '{run_repo}' != '{repo}'\", file=sys.stderr)
    sys.exit(1)

run_id = master_run['id']

# 2. Query artifacts with EXACT name only
expected_name = f'master-{target}.json'
artifacts_url = f'{api_base}/repos/{repo}/actions/runs/{run_id}/artifacts?name={urllib.parse.quote(expected_name)}&per_page=100'

try:
    req_art = urllib.request.Request(artifacts_url, headers=headers)
    with urllib.request.urlopen(req_art) as resp:
        art_data = json.loads(resp.read().decode('utf-8'))
except Exception as e:
    print(f'fetch-master FAILED: query artifacts failed ({e})', file=sys.stderr)
    sys.exit(1)

# Exact name filter and unexpired
matching_artifacts = [
    a for a in art_data.get('artifacts', [])
    if a.get('name') == expected_name and not a.get('expired', False)
]

if len(matching_artifacts) == 0:
    print(f'fetch-master: no non-expired artifact with exact name {expected_name}; valid absent.')
    sys.exit(0)

if len(matching_artifacts) > 1:
    print(f'fetch-master FAILED: multiple ({len(matching_artifacts)}) artifacts found with name {expected_name}', file=sys.stderr)
    sys.exit(1)

target_art = matching_artifacts[0]
art_id = target_art['id']

# 3. Digest check
digest_str = target_art.get('digest', '')
if not digest_str:
    print(f'fetch-master FAILED: artifact {art_id} has no digest', file=sys.stderr)
    sys.exit(1)

if digest_str.startswith('sha256:'):
    exp_digest_hex = digest_str[7:].lower()
else:
    exp_digest_hex = digest_str.split(':')[-1].lower()

if len(exp_digest_hex) != 64:
    print(f'fetch-master FAILED: invalid digest format: {digest_str}', file=sys.stderr)
    sys.exit(1)

# 4. Download artifact with redirect disabled, then fetch Location without Authorization
class NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

opener = urllib.request.build_opener(NoRedirectHandler)
download_url = f'{api_base}/repos/{repo}/actions/artifacts/{art_id}/zip'
req_dl = urllib.request.Request(download_url, headers=headers)

location = None
raw_bytes = None
try:
    resp = opener.open(req_dl)
    raw_bytes = resp.read()
except urllib.error.HTTPError as e:
    if e.code in (301, 302, 303, 307, 308):
        location = e.headers.get('Location')
    else:
        print(f'fetch-master FAILED: download request returned HTTP {e.code}', file=sys.stderr)
        sys.exit(1)
except Exception as e:
    print(f'fetch-master FAILED: download request error ({e})', file=sys.stderr)
    sys.exit(1)

if location:
    blob_url = urllib.parse.urljoin(download_url, location)
    req_blob = urllib.request.Request(blob_url, headers={'User-Agent': 'iyi-ci-fetch-master'})
    try:
        with urllib.request.urlopen(req_blob) as blob_resp:
            raw_bytes = blob_resp.read()
    except urllib.error.HTTPError as e:
        print(f'fetch-master FAILED: blob download returned HTTP {e.code}', file=sys.stderr)
        sys.exit(1)
    except Exception as e:
        print(f'fetch-master FAILED: blob download error ({e})', file=sys.stderr)
        sys.exit(1)

if raw_bytes is None:
    print('fetch-master FAILED: no bytes received from artifact download', file=sys.stderr)
    sys.exit(1)

# 5. Payload check: Refuse PK\x03\x04 (zip)
if raw_bytes.startswith(b'PK\x03\x04'):
    print('fetch-master FAILED: received ZIP payload (starts with PK\\x03\\x04); expected raw JSON from archive: false', file=sys.stderr)
    sys.exit(1)

# 6. Verify sha256 match
actual_sha256 = hashlib.sha256(raw_bytes).hexdigest().lower()
if actual_sha256 != exp_digest_hex:
    print(f'fetch-master FAILED: sha256 mismatch (expected {exp_digest_hex}, got {actual_sha256})', file=sys.stderr)
    sys.exit(1)

# 7. Write output and provenance sidecar
out_dir = os.path.dirname(out)
if out_dir:
    os.makedirs(out_dir, exist_ok=True)

with open(out, 'wb') as f:
    f.write(raw_bytes)

write_sidecar(out, actual_sha256, run_id, run_repo, '.github/workflows/iyi.yml', 'refs/heads/master')
print(f'fetch-master: successfully downloaded and verified {out}')
" "$out" "$target" "$repo" "$token"
}

# 7. git-diff-check: validates run observations against git diff
git_diff_check() {
  local master_snapshot=""
  local cached_json=""
  local repo_dir="$REPO"
  local changed_files_file=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --master-snapshot) master_snapshot="$2"; shift 2 ;;
      --cached-json) cached_json="$2"; shift 2 ;;
      --repo) repo_dir="$2"; shift 2 ;;
      --changed-files) changed_files_file="$2"; shift 2 ;;
      *) echo "Unknown option: $1" >&2; return 1 ;;
    esac
  done

  if [ -z "$master_snapshot" ] || [ ! -f "$master_snapshot" ]; then
    echo "git-diff-check: master snapshot not found; skipping check."
    return 0
  fi

  "$PY" -c "
import json, sys, os, subprocess

master_file, cached_file, repo, changed_files_arg = sys.argv[1:5]

with open(master_file) as f:
    master_data = json.load(f)
with open(cached_file) as f:
    cached_data = json.load(f)

if changed_files_arg and os.path.exists(changed_files_arg):
    with open(changed_files_arg) as f:
        changed_files = set(line.strip() for line in f if line.strip())
    print(f'git-diff-check: using {len(changed_files)} changed files from {changed_files_arg}')
else:
    producer_sha = master_data.get('producer', {}).get('sha', '').strip()
    if not producer_sha:
        print('git-diff-check: no producer sha in snapshot; skipping.')
        sys.exit(0)

    res = subprocess.run(['git', '-C', repo, 'rev-parse', '--verify', f'{producer_sha}^{{commit}}'],
                         capture_output=True, text=True)
    if res.returncode != 0:
        print(f'git-diff-check: producer commit {producer_sha} not in shallow clone; skipping.')
        sys.exit(0)

    res_diff = subprocess.run(['git', '-C', repo, 'diff', '--name-only', producer_sha, 'HEAD'],
                              capture_output=True, text=True)
    if res_diff.returncode != 0:
        print('git-diff-check: git diff failed; skipping.')
        sys.exit(0)

    changed_files = set(line.strip() for line in res_diff.stdout.splitlines() if line.strip())
    print(f'git-diff-check: {len(changed_files)} changed files between {producer_sha[:8]} and HEAD')
changed_files = {os.path.normcase(path).replace(chr(92), '/') for path in changed_files}

def extract_test_id(obj):
    if not isinstance(obj, dict):
        return None
    test_obj = obj.get('test')
    if isinstance(test_obj, dict) and 'root' in test_obj and 'path' in test_obj:
        return (str(test_obj['root']), str(test_obj['path']))
    if 'root' in obj and 'path' in obj:
        return (str(obj['root']), str(obj['path']))
    return None

def is_file_observation(obs):
    kind = obs.get('kind', '')
    root = obs.get('root', '')
    if root in ('abs', 'host', 'scratch', 'env'):
        return False
    return kind.startswith('file_') or kind in ('dir_list', 'file', 'path_binding')

def map_obs_to_repo_path(obs, test_entry, repo_root):
    obs_root = obs.get('root', '')
    obs_path = obs.get('path', '')
    if obs_root == 'toolchain':
        return os.path.normpath(os.path.join('src', obs_path))
    roots = test_entry.get('roots', {})
    if isinstance(roots, dict) and obs_root in roots:
        abs_p = os.path.normpath(os.path.join(roots[obs_root], obs_path))
        try:
            rel = os.path.relpath(abs_p, repo_root)
            if not rel.startswith('..'):
                return rel
        except ValueError:
            pass
    if obs_root == 'src':
        test_obj = test_entry.get('test', {})
        tpath = test_obj.get('path', '')
        tdir = os.path.dirname(tpath)
        combined = os.path.normpath(os.path.join(tdir, obs_path)) if tdir else obs_path
        if os.path.exists(os.path.join(repo_root, combined)):
            return combined
        if os.path.exists(os.path.join(repo_root, obs_path)):
            return os.path.normpath(obs_path)
        return combined
    return os.path.normpath(obs_path)

def changed_observation(obs, repo_path):
    repo_path = os.path.normcase(repo_path).replace(chr(92), '/')
    obs_path = os.path.normcase(obs.get('path', '')).replace(chr(92), '/')
    if repo_path in changed_files or obs_path in changed_files:
        return True
    if obs.get('kind') == 'path_binding':
        return any(repo_path.startswith(changed + '/') for changed in changed_files)
    return False

master_records = {}
for r in master_data.get('records', []):
    rid = extract_test_id(r)
    if not rid:
        print(f'git-diff-check FAILED: master snapshot record missing canonical test {{root, path}}: {r}', file=sys.stderr)
        sys.exit(1)
    if rid in master_records:
        print(f'git-diff-check FAILED: duplicate test identity in master snapshot: {rid[0]}:{rid[1]}', file=sys.stderr)
        sys.exit(1)
    master_records[rid] = r

cached_tests = {}
for t in cached_data.get('tests', []):
    tid = extract_test_id(t)
    if not tid:
        print(f'git-diff-check FAILED: cached test entry missing canonical test {{root, path}}: {t}', file=sys.stderr)
        sys.exit(1)
    if tid in cached_tests:
        print(f'git-diff-check FAILED: duplicate test identity in cached results: {tid[0]}:{tid[1]}', file=sys.stderr)
        sys.exit(1)
    cached_tests[tid] = t

errors = []
snap_ns = master_data.get('namespace', 'master')

# Direction 1: Reject changed tracked input hit
for tid, t in cached_tests.items():
    tid_str = f\"{tid[0]}:{tid[1]}\"
    if t.get('cached') and t.get('reuse') == 'hit':
        source = t.get('source', '')
        if snap_ns:
            if source == 'local':
                errors.append(f\"Hit test {tid_str} hit from local cache instead of master namespace '{snap_ns}' (local hit substitution)\")
            elif source != snap_ns:
                errors.append(f\"Hit test {tid_str} hit with source '{source}' instead of '{snap_ns}' (namespace substitution)\")

        rec = master_records.get(tid)
        if not rec:
            continue

        t_prof = t.get('profile')
        rec_prof = rec.get('profile')
        rec_prof_fp = rec_prof.get('fp') if isinstance(rec_prof, dict) else rec_prof
        if t_prof and rec_prof_fp and t_prof != rec_prof_fp:
            errors.append(f'Hit test {tid_str} hit a master receipt whose profile differs (receipt {rec_prof_fp}, runner {t_prof})')

        for obs in rec.get('trace', {}).get('observations', []):
            if not is_file_observation(obs):
                continue
            repo_path = map_obs_to_repo_path(obs, t, repo)
            if changed_observation(obs, repo_path):
                errors.append(f\"Hit test {tid_str} observed changed file {repo_path}\")

# Direction 2: Reject equal-build eligible unchanged-files miss
for tid, t in cached_tests.items():
    tid_str = f\"{tid[0]}:{tid[1]}\"
    reuse = t.get('reuse', '')
    if reuse == 'miss':
        rec = master_records.get(tid)
        if not rec:
            continue

        status = t.get('status', '')
        reason = str(t.get('reason', ''))
        if t.get('reuse') == 'not reusable' or status == 'does not build' or 'not reusable' in reason or 'does not build' in reason:
            continue

        if t.get('blocked') is True or 'blocked' in reason:
            continue

        t_prof = t.get('profile')
        rec_prof = rec.get('profile')
        rec_prof_fp = rec_prof.get('fp') if isinstance(rec_prof, dict) else rec_prof
        if t_prof and rec_prof_fp and t_prof != rec_prof_fp:
            continue
        if 'profile' in reason:
            continue

        t_build = t.get('portable_build')
        rec_build = rec.get('build')
        rec_b_hex = rec_build.get('build') if isinstance(rec_build, dict) else rec_build
        if not (t_build and rec_b_hex and str(t_build).lower() == str(rec_b_hex).lower()):
            continue

        has_changed_input = False
        for obs in rec.get('trace', {}).get('observations', []):
            if not is_file_observation(obs):
                continue
            repo_path = map_obs_to_repo_path(obs, t, repo)
            if changed_observation(obs, repo_path):
                has_changed_input = True
                break

        if not has_changed_input:
            errors.append(f\"Missed test {tid_str} has equal build and unchanged observed inputs but missed\")

if errors:
    print(f'git-diff-check FAILED with {len(errors)} errors:', file=sys.stderr)
    for e in errors:
        print(f'  {e}', file=sys.stderr)
    sys.exit(1)

print('git-diff-check PASSED: all cached hits and misses respected git diff.')
" "$master_snapshot" "$cached_json" "$repo_dir" "$changed_files_file"
}

# 8. test-comparator-negatives: proves negative and discrimination rules for CI consumers
test_comparator_negatives() {
  echo "== Running CI evidence comparator negative and discrimination fixtures =="
  "$PY" "$REPO/bench/test_frames_equivalent.py"
  # A file, not `python -c "..."`: at 31,688 bytes the program is within a
  # kilobyte of the 32,767 characters a Windows process may be given.
  local prog
  prog="$(mktemp /tmp/comparator-negatives.XXXXXX)"
  [ "$WINDOWS" -eq 0 ] || prog="$(cygpath -m "$prog")"
  cat > "$prog" <<'PYEOF'
import os, sys, json, tempfile, subprocess, shutil
repo = sys.argv[1]
stale_ci = os.path.join(repo, 'bench/stale_ci.sh')

work = tempfile.mkdtemp(prefix='comp_neg_')
empty_repo = os.path.join(work, 'empty_repo')
os.makedirs(empty_repo, exist_ok=True)
empty_diff = os.path.join(work, 'empty_diff.txt')
with open(empty_diff, 'w') as f:
    pass

def run_cmd(subcmd, args, cwd=None):
    cmd = [os.environ.get('STALE_BASH', 'bash'), stale_ci, subcmd] + args
    return subprocess.run(cmd, cwd=cwd or work, capture_output=True, text=True)

def assert_negative(subcmd, args, expected_msg, cwd=None):
    res = run_cmd(subcmd, args, cwd=cwd)
    combined = res.stdout + res.stderr
    assert res.returncode == 1, f'{subcmd} expected exit 1, got {res.returncode}. Output:\n{combined}'
    assert expected_msg in combined, f'{subcmd} expected "{expected_msg}" in output. Output:\n{combined}'

def assert_positive(subcmd, args, cwd=None):
    res = run_cmd(subcmd, args, cwd=cwd)
    combined = res.stdout + res.stderr
    assert res.returncode == 0, f'{subcmd} expected exit 0, got {res.returncode}. Output:\n{combined}'
    assert 'PASSED' in combined, f'{subcmd} expected PASSED in output. Output:\n{combined}'

# --- 1. assert-hits cases ---
snap_valid = os.path.join(work, 'snap_valid.json')
with open(snap_valid, 'w') as f:
    json.dump({
        'namespace': 'run:100',
        'records': [
            {'test': {'root': 'src', 'path': 'a.iyi'}},
            {'test': {'root': 'src', 'path': 'b.iyi'}}
        ]
    }, f)

# Duplicate identities in results
f_dup_results = os.path.join(work, 'ah_dup_res.json')
with open(f_dup_results, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'},
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_dup_results, '--snapshot', snap_valid], 'duplicate test identity')

# Duplicate identities in snapshot
snap_dup = os.path.join(work, 'snap_dup.json')
with open(snap_dup, 'w') as f:
    json.dump({
        'namespace': 'run:100',
        'records': [
            {'test': {'root': 'src', 'path': 'a.iyi'}},
            {'test': {'root': 'src', 'path': 'a.iyi'}}
        ]
    }, f)
f_valid_hits = os.path.join(work, 'ah_valid_hits.json')
with open(f_valid_hits, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'},
        {'test': {'root': 'src', 'path': 'b.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_valid_hits, '--snapshot', snap_dup], 'snapshot contains duplicate test identity')

# Equal-count wrong IDs
f_wrong_ids = os.path.join(work, 'ah_wrong_ids.json')
with open(f_wrong_ids, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'},
        {'test': {'root': 'src', 'path': 'c.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_wrong_ids, '--snapshot', snap_valid], 'hit identity set does not match snapshot identity set')

# Missing IDs
f_missing_ids = os.path.join(work, 'ah_missing_ids.json')
with open(f_missing_ids, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_missing_ids, '--snapshot', snap_valid], 'Missing 1 hits')

# Unexpected IDs
snap_single = os.path.join(work, 'snap_single.json')
with open(snap_single, 'w') as f:
    json.dump({'namespace': 'run:100', 'records': [{'test': {'root': 'src', 'path': 'a.iyi'}}]}, f)
assert_negative('assert-hits', ['--json', f_valid_hits, '--snapshot', snap_single], 'Unexpected 1 hits')

# Local hit substitution
f_local_sub = os.path.join(work, 'ah_local_sub.json')
with open(f_local_sub, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'local'},
        {'test': {'root': 'src', 'path': 'b.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_local_sub, '--snapshot', snap_valid], 'local hit substitution')

# Namespace substitution
f_ns_sub = os.path.join(work, 'ah_ns_sub.json')
with open(f_ns_sub, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:other'},
        {'test': {'root': 'src', 'path': 'b.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_ns_sub, '--snapshot', snap_valid], 'namespace substitution')

# Unexcused miss
f_unexcused = os.path.join(work, 'ah_unexcused.json')
with open(f_unexcused, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': False, 'reuse': 'miss', 'reason': 'changed'},
        {'test': {'root': 'src', 'path': 'b.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_negative('assert-hits', ['--json', f_unexcused, '--snapshot', snap_valid], 'tests did not hit from cache')

# Excused not reusable (not in snapshot)
f_excused = os.path.join(work, 'ah_excused.json')
with open(f_excused, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'},
        {'test': {'root': 'src', 'path': 'b.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'},
        {'test': {'root': 'src', 'path': 'clock.iyi'}, 'cached': False, 'reuse': 'not reusable', 'reason': 'clock'}
    ]}, f)
assert_positive('assert-hits', ['--json', f_excused, '--snapshot', snap_valid])

# Colliding basenames don't collapse (both distinct pass)
snap_col = os.path.join(work, 'snap_col.json')
with open(snap_col, 'w') as f:
    json.dump({'namespace': 'run:100', 'records': [
        {'test': {'root': 'src', 'path': 'd1/t.iyi'}},
        {'test': {'root': 'src', 'path': 'd2/t.iyi'}}
    ]}, f)
f_col_pass = os.path.join(work, 'ah_col_pass.json')
with open(f_col_pass, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'd1/t.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'},
        {'test': {'root': 'src', 'path': 'd2/t.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_positive('assert-hits', ['--json', f_col_pass, '--snapshot', snap_col])

# Nested identities pass
snap_nest = os.path.join(work, 'snap_nest.json')
with open(snap_nest, 'w') as f:
    json.dump({'namespace': 'run:100', 'records': [
        {'test': {'root': 'src', 'path': 'deep/sub/dir/test.iyi'}}
    ]}, f)
f_nest_pass = os.path.join(work, 'ah_nest_pass.json')
with open(f_nest_pass, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'deep/sub/dir/test.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:100'}
    ]}, f)
assert_positive('assert-hits', ['--json', f_nest_pass, '--snapshot', snap_nest])

# --- 2. shadow-audit cases ---
sa_dir = os.path.join(work, 'sa_run')
os.makedirs(sa_dir, exist_ok=True)

# Verdict mismatch (cached pass vs fresh fail)
c_fail = os.path.join(work, 'sa_c_fail.json')
with open(c_fail, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'pass', 'cached': True, 'reuse': 'hit', 'source': 'master'}
    ]}, f)
f_fail = os.path.join(work, 'sa_f_fail.json')
with open(f_fail, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'fail', 'cached': False, 'reuse': 'miss'}
    ]}, f)
assert_negative('shadow-audit', ['--cached-json', c_fail, '--fresh-json', f_fail], 'verdict mismatch', cwd=sa_dir)
assert os.path.exists(os.path.join(sa_dir, '.disagreement_marker')), 'shadow-audit must write .disagreement_marker'
os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Portable build mismatch in test result
c_build = os.path.join(work, 'sa_c_build.json')
with open(c_build, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'pass', 'cached': True, 'reuse': 'hit', 'source': 'master', 'portable_build': 'b1'}
    ]}, f)
f_build = os.path.join(work, 'sa_f_build.json')
with open(f_build, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'pass', 'cached': False, 'reuse': 'miss', 'portable_build': 'b2'}
    ]}, f)
assert_negative('shadow-audit', ['--cached-json', c_build, '--fresh-json', f_build], 'portable Build mismatch', cwd=sa_dir)
if os.path.exists(os.path.join(sa_dir, '.disagreement_marker')):
    os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Local hit substitution
c_loc = os.path.join(work, 'sa_c_loc.json')
with open(c_loc, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'pass', 'cached': True, 'reuse': 'hit', 'source': 'local'}
    ]}, f)
f_pass = os.path.join(work, 'sa_f_pass.json')
with open(f_pass, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'pass', 'cached': False, 'reuse': 'miss'}
    ]}, f)
assert_negative('shadow-audit', ['--cached-json', c_loc, '--fresh-json', f_pass, '--namespace', 'master'], 'local hit substitution', cwd=sa_dir)
if os.path.exists(os.path.join(sa_dir, '.disagreement_marker')):
    os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Namespace substitution
c_ns = os.path.join(work, 'sa_c_ns.json')
with open(c_ns, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'a.iyi'}, 'status': 'pass', 'cached': True, 'reuse': 'hit', 'source': 'run:other'}
    ]}, f)
assert_negative('shadow-audit', ['--cached-json', c_ns, '--fresh-json', f_pass, '--namespace', 'master'], 'namespace substitution', cwd=sa_dir)
if os.path.exists(os.path.join(sa_dir, '.disagreement_marker')):
    os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Missing fresh test
f_empty = os.path.join(work, 'sa_f_empty.json')
with open(f_empty, 'w') as f:
    json.dump({'tests': []}, f)
assert_negative('shadow-audit', ['--cached-json', c_fail, '--fresh-json', f_empty], 'missing from fresh audit', cwd=sa_dir)
if os.path.exists(os.path.join(sa_dir, '.disagreement_marker')):
    os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Snapshot Build mismatch
snap_b1 = os.path.join(work, 'snap_b1.json')
with open(snap_b1, 'w') as f:
    json.dump({'records': [{'test': {'root': 'src', 'path': 'a.iyi'}, 'build': {'build': 'hash1'}, 'trace': {'observations': []}}]}, f)
snap_b2 = os.path.join(work, 'snap_b2.json')
with open(snap_b2, 'w') as f:
    json.dump({'records': [{'test': {'root': 'src', 'path': 'a.iyi'}, 'build': {'build': 'hash2'}, 'trace': {'observations': []}}]}, f)
assert_negative('shadow-audit', ['--cached-json', c_fail, '--fresh-json', f_pass, '--cached-snapshot', snap_b1, '--fresh-snapshot', snap_b2], 'portable Build mismatch in snapshots', cwd=sa_dir)
if os.path.exists(os.path.join(sa_dir, '.disagreement_marker')):
    os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Ordered observations mismatch
snap_obs1 = os.path.join(work, 'snap_obs1.json')
with open(snap_obs1, 'w') as f:
    json.dump({'records': [{'test': {'root': 'src', 'path': 'a.iyi'}, 'build': {'build': 'hash1'}, 'trace': {'observations': [{'path': 'p1'}]}}]}, f)
snap_obs2 = os.path.join(work, 'snap_obs2.json')
with open(snap_obs2, 'w') as f:
    json.dump({'records': [{'test': {'root': 'src', 'path': 'a.iyi'}, 'build': {'build': 'hash1'}, 'trace': {'observations': [{'path': 'p2'}]}}]}, f)
assert_negative('shadow-audit', ['--cached-json', c_fail, '--fresh-json', f_pass, '--cached-snapshot', snap_obs1, '--fresh-snapshot', snap_obs2], 'ordered trace observation mismatch', cwd=sa_dir)
if os.path.exists(os.path.join(sa_dir, '.disagreement_marker')):
    os.remove(os.path.join(sa_dir, '.disagreement_marker'))

# Matching pass
assert_positive('shadow-audit', ['--cached-json', c_fail, '--fresh-json', f_pass, '--cached-snapshot', snap_b1, '--fresh-snapshot', snap_b1], cwd=sa_dir)

# Profile parity: a differing profile must be refused and audited, never hit.
def write_fixture(name, value):
    path = os.path.join(work, name + '.json')
    with open(path, 'w') as f:
        json.dump(value, f)
    return path

def changed(value, **updates):
    result = json.loads(json.dumps(value))
    result.update(updates)
    return result

identity = {'root': 'src', 'path': 'a.iyi'}
profile_a = {'fp': 'pA', 'kernel': 'kA', 'argv': ['test'], 'cwd': identity,
             'rlimits': {'open_files': 1024}, 'cgroup_mem': None, 'loader_vars': 'cleared'}
profile_b = changed(profile_a, fp='pB', kernel='kB')
observations = [{'path': 'one'}, {'path': 'two'}]
producer_record = {'test': identity, 'profile': profile_a, 'build': {'build': 'hash1'},
                   'trace': {'observations': observations}}
audit_record = changed(producer_record, profile=profile_b)
refusal_test = {'test': identity, 'status': 'pass', 'cached': False, 'reuse': 'miss',
                'reason': 'profile changed', 'profile': 'pB', 'portable_build': 'hash1'}
fresh_test = changed(refusal_test)
profile_snapshot = write_fixture('profile_producer', {'namespace': 'run:100', 'records': [producer_record]})
refusal_json = write_fixture('profile_refusal', {'tests': [refusal_test]})
profile_hit = changed(refusal_test, cached=True, reuse='hit', source='run:100')
profile_hit_json = write_fixture('profile_wrong_hit', {'tests': [profile_hit]})
equal_miss = write_fixture('profile_equal_miss', {'tests': [changed(refusal_test, profile='pA')]})
missing_profile_snap = write_fixture('profile_missing_snap', {'namespace': 'run:100',
                                      'records': [{'test': identity}]})
missing_profile_miss = write_fixture('profile_missing_miss', {'tests': [
    {'test': identity, 'status': 'pass', 'cached': False, 'reuse': 'miss'}]})
profile_args = ['--json', refusal_json, '--snapshot', profile_snapshot]
assert_positive('assert-hits', profile_args + ['--allow-profile-refusal'])
assert_negative('assert-hits', profile_args, 'did not hit')
assert_negative('assert-hits', ['--json', profile_hit_json, '--snapshot', profile_snapshot,
                              '--allow-profile-refusal'], 'profile differs')
assert_negative('assert-hits', ['--json', profile_hit_json, '--snapshot', profile_snapshot], 'profile differs')
assert_negative('assert-hits', ['--json', equal_miss, '--snapshot', profile_snapshot,
                              '--allow-profile-refusal'], 'did not hit')
assert_negative('assert-hits', ['--json', missing_profile_miss, '--snapshot', missing_profile_snap,
                              '--allow-profile-refusal'], 'did not hit')
assert_negative('assert-hits', ['--json', write_fixture('profile_refusal_link', {'tests': [changed(refusal_test, reason='link changed')]}),
                              '--snapshot', profile_snapshot, '--allow-profile-refusal'], 'reason=link changed profile differs')

# One run can contain both a valid hit and a profile refusal.
other_identity = {'root': 'src', 'path': 'b.iyi'}
other_record = changed(audit_record, test=other_identity)
other_hit = changed(profile_hit, test=other_identity)
other_fresh = changed(fresh_test, test=other_identity)
mixed_snapshot = write_fixture('profile_mixed_snapshot', {'namespace': 'run:100',
                               'records': [producer_record, other_record]})
mixed_results = write_fixture('profile_mixed_results', {'tests': [refusal_test, other_hit]})
mixed_args = ['--json', mixed_results, '--snapshot', mixed_snapshot, '--allow-profile-refusal']
mixed_result = run_cmd('assert-hits', mixed_args)
mixed_output = mixed_result.stdout + mixed_result.stderr
assert mixed_result.returncode == 0, mixed_output
assert '1 of 2 tests hit from cache' in mixed_output, mixed_output
assert '1 imported receipts refused' in mixed_output, mixed_output
assert_negative('assert-hits', ['--json', refusal_json, '--snapshot', mixed_snapshot,
                              '--allow-profile-refusal'], 'Missing 1 hits')

def shadow_fixture(name, cached, fresh, producer, audit):
    return ['--cached-json', write_fixture(name + '_cached', {'tests': cached}),
            '--fresh-json', write_fixture(name + '_fresh', {'tests': fresh}),
            '--cached-snapshot', write_fixture(name + '_producer', {'namespace': 'run:100', 'records': producer}),
            '--fresh-snapshot', write_fixture(name + '_audit', {'records': audit})]

marker = os.path.join(sa_dir, '.disagreement_marker')
def shadow_negative(name, cached, fresh, producer, audit, message):
    args = shadow_fixture(name, cached, fresh, producer, audit)
    assert_negative('shadow-audit', args, message, cwd=sa_dir)
    assert os.path.exists(marker), f'shadow-audit {name} must write .disagreement_marker'
    os.remove(marker)

refused_args = shadow_fixture('refused_ok', [refusal_test], [fresh_test], [producer_record], [audit_record])
assert_positive('shadow-audit', refused_args, cwd=sa_dir)
mixed_shadow_args = shadow_fixture('mixed_profiles', [refusal_test, other_hit], [fresh_test, other_fresh],
                                   [producer_record, other_record], [audit_record, other_record])
mixed_shadow = run_cmd('shadow-audit', mixed_shadow_args, cwd=sa_dir)
mixed_shadow_output = mixed_shadow.stdout + mixed_shadow.stderr
assert mixed_shadow.returncode == 0, mixed_shadow_output
assert '1 cached hits verified' in mixed_shadow_output, mixed_shadow_output
assert '1 receipts refused' in mixed_shadow_output, mixed_shadow_output
old_actions = os.environ.get('GITHUB_ACTIONS')
try:
    os.environ['GITHUB_ACTIONS'] = 'true'
    notice_result = run_cmd('shadow-audit', refused_args, cwd=sa_dir)
    notice_output = notice_result.stdout + notice_result.stderr
    assert notice_result.returncode == 0, notice_output
    assert notice_output.count('::notice title=Cross-machine hits not exercised::') == 1, notice_output
    assert 'kA -> kB' in notice_output, notice_output
finally:
    if old_actions is None:
        os.environ.pop('GITHUB_ACTIONS', None)
    else:
        os.environ['GITHUB_ACTIONS'] = old_actions

same_hit = changed(profile_hit, profile='pA')
same_fresh = changed(fresh_test, profile='pA')
same_args = shadow_fixture('profile_hit_ok', [same_hit], [same_fresh], [producer_record], [producer_record])
assert_positive('shadow-audit', same_args, cwd=sa_dir)

bad_build = changed(audit_record, build={'build': 'hash2'})
shadow_negative('refused_build', [refusal_test], [fresh_test], [producer_record], [bad_build],
                'portable Build mismatch in snapshots')
bad_observations = changed(audit_record, trace={'observations': list(reversed(observations))})
shadow_negative('refused_observations', [refusal_test], [fresh_test], [producer_record], [bad_observations],
                'ordered trace observation mismatch')
shadow_negative('refused_verdict', [refusal_test], [changed(fresh_test, status='fail')],
                [producer_record], [audit_record], 'verdict mismatch')
shadow_negative('refused_both_fail', [changed(refusal_test, status='fail')], [changed(fresh_test, status='fail')],
                [producer_record], [audit_record], 'verdict mismatch')
shadow_negative('refused_tainted', [changed(refusal_test, reuse='not reusable')], [fresh_test],
                [producer_record], [audit_record], 'profile refusal was not an uncached miss')
shadow_negative('refused_cached_miss', [changed(refusal_test, cached=True)], [fresh_test],
                [producer_record], [audit_record], 'profile refusal was not an uncached miss')
shadow_negative('refused_incomplete', [changed(refusal_test, reason='trace incomplete')], [fresh_test],
                [producer_record], [audit_record], 'profile refusal names a reason other than its profile')
shadow_negative('refused_link', [changed(refusal_test, reason='link changed')], [fresh_test],
                [producer_record], [audit_record], 'profile refusal names a reason other than its profile')
shadow_negative('refused_unnamed', [{k: v for k, v in refusal_test.items() if k != 'reason'}], [fresh_test],
                [producer_record], [audit_record], 'profile refusal names no reason')
shadow_negative('refused_blocked', [changed(refusal_test, blocked=True)], [fresh_test],
                [producer_record], [audit_record], 'profile refusal has a blocker')
same_parts = changed(audit_record, profile=changed(profile_a, fp='pB'))
shadow_negative('refused_same_parts', [refusal_test], [fresh_test], [producer_record], [same_parts],
                'profile fp differs but no recorded component does')
different_argv = changed(audit_record, profile=changed(profile_a, fp='pB', argv=['other']))
shadow_negative('refused_argv', [refusal_test], [fresh_test], [producer_record], [different_argv],
                'profile differs outside runner parity: argv')
wrong_fresh_fp = changed(audit_record, profile=changed(profile_b, fp='pC'))
shadow_negative('refused_fresh_fp', [refusal_test], [fresh_test], [producer_record], [wrong_fresh_fp],
                'runner computed more than one profile')
shadow_negative('refused_fresh_test_fp', [refusal_test], [changed(fresh_test, profile='pC')],
                [producer_record], [audit_record], 'runner computed more than one profile')
shadow_negative('refused_no_fresh_record', [refusal_test], [fresh_test], [producer_record], [],
                'refused receipt has no fresh audit receipt')
shadow_negative('refused_no_fresh_test', [refusal_test], [], [producer_record], [audit_record],
                'missing from fresh audit')
shadow_negative('nothing_audited', [changed(refusal_test, profile='pA')], [fresh_test],
                [producer_record], [audit_record], 'nothing audited')
shadow_negative('hit_wrong_profile', [profile_hit], [fresh_test], [producer_record], [audit_record],
                'hit a receipt whose profile differs')
equal_fp_wrong_parts = changed(audit_record, profile=changed(profile_b, fp='pA'))
shadow_negative('hit_inconsistent_components', [same_hit], [same_fresh], [producer_record], [equal_fp_wrong_parts],
                'profile fp disagrees with its components')
shadow_negative('refused_missing_components', [refusal_test], [fresh_test], [producer_record],
                [changed(audit_record, profile='pB')], 'lacks recorded profile components')
shadow_negative('refused_result_build', [changed(refusal_test, portable_build='other')], [fresh_test],
                [producer_record], [audit_record], 'portable Build mismatch')
shadow_negative('refused_missing_build', [refusal_test], [fresh_test], [producer_record],
                [changed(audit_record, build={})], 'portable Build mismatch in snapshots')
shadow_negative('refused_missing_observations', [refusal_test], [fresh_test], [producer_record],
                [changed(audit_record, trace={})], 'ordered trace observation mismatch')

# A fresh Windows runner on another image of the same label has another profile
# and, with it, another linker driver (Visual Studio): its toolchain digest
# misses first, naming the linker, and the producer's portable Build differs
# from its own by that part alone (run 49811264667: 17 receipts, 'toolchain
# changed (linker sha256)', profile differs). That refusal is allowed and still
# audited; a drift in anything else is not.
tc_names = ['build inputs', 'iyi version', 'compiler description', 'compiler sha256',
            'LLVM library path', 'LLVM library sha256', 'LLVM linked static',
            'linker path', 'linker version line', 'linker sha256']
def tc_parts(**moved):
    return {name: moved.get(name.replace(' ', '_'), 'p' + str(i)) for i, name in enumerate(tc_names)}
def build_of(digest, **updates):
    build = {'build': digest, 'toolchain': 't' + digest, 'behavior': 'bh', 'callpath': 'cp', 'link': 'lk',
             'cenv': 'ce', 'toolchain_parts': tc_parts()}
    build.update(updates)
    return build
linker_names = 'toolchain changed (linker sha256)'
linker_producer = changed(producer_record, build=build_of('hashP'))
linker_audit = changed(audit_record, build=build_of('hashA', toolchain_parts=tc_parts(linker_sha256='moved')))
linker_test = changed(refusal_test, reason=linker_names, portable_build='hashA')
linker_fresh = changed(linker_test)
linker_snapshot = write_fixture('linker_producer', {'namespace': 'run:100', 'records': [linker_producer]})
linker_args = ['--json', write_fixture('linker_refusal', {'tests': [linker_test]}), '--snapshot', linker_snapshot,
               '--allow-profile-refusal']
assert_positive('assert-hits', linker_args)
for names in ('linker path', 'linker version line, linker sha256', 'linker path, linker version line, linker sha256'):
    assert_positive('assert-hits', ['--json', write_fixture('linker_refusal_names', {'tests': [
        changed(linker_test, reason=f'toolchain changed ({names})')]}), '--snapshot', linker_snapshot,
        '--allow-profile-refusal'])
assert_negative('assert-hits', linker_args[:4], 'did not hit')
for reason in ('toolchain changed (compiler sha256)', 'toolchain changed (linker sha256, compiler sha256)',
               'toolchain changed (LLVM library sha256)', 'toolchain changed (build inputs)', 'toolchain changed ()',
               'toolchain changed', 'toolchain changed (the receipt keeps no components)', 'behavior changed',
               'toolchain changed (linker sha256) and more'):
    assert_negative('assert-hits', ['--json', write_fixture('linker_other', {'tests': [
        changed(linker_test, reason=reason)]}), '--snapshot', linker_snapshot, '--allow-profile-refusal'],
        'reason=' + reason)
# A linker that moved under an equal profile is not an image's drift.
assert_negative('assert-hits', ['--json', write_fixture('linker_equal_profile', {'tests': [
    changed(linker_test, profile='pA')]}), '--snapshot', linker_snapshot, '--allow-profile-refusal'], 'did not hit')

linker_shadow = shadow_fixture('linker_ok', [linker_test], [linker_fresh], [linker_producer], [linker_audit])
linker_ok = run_cmd('shadow-audit', linker_shadow, cwd=sa_dir)
linker_ok_output = linker_ok.stdout + linker_ok.stderr
assert linker_ok.returncode == 0, linker_ok_output
assert '1 receipts refused' in linker_ok_output and '1 of them also under another linker driver' in linker_ok_output, linker_ok_output
def linker_negative(name, message, audit=None, producer=None, cached=None, fresh=None):
    shadow_negative(name, [cached or linker_test], [fresh or linker_fresh], [producer or linker_producer],
                    [audit or linker_audit], message)
# A real drift under the same refusal: each Build component but the toolchain's linker part is the same digest.
for comp in ('behavior', 'callpath', 'link', 'cenv'):
    linker_negative('linker_drift_' + comp, f'{comp} differs, not only the linker',
                    audit=changed(linker_audit, build=build_of('hashA', toolchain_parts=tc_parts(linker_sha256='moved'),
                                                               **{comp: 'drifted'})))
linker_negative('linker_drift_compiler', 'toolchain differs in compiler sha256, linker sha256',
                audit=changed(linker_audit, build=build_of('hashA', toolchain_parts=tc_parts(
                    linker_sha256='moved', compiler_sha256='moved'))))
linker_negative('linker_drift_unnamed', 'toolchain differs in compiler sha256',
                audit=changed(linker_audit, build=build_of('hashA', toolchain_parts=tc_parts(compiler_sha256='moved'))))
linker_negative('linker_no_difference', 'toolchain differs in nothing, the refusal names linker sha256',
                audit=changed(linker_audit, build=build_of('hashA')))
linker_negative('linker_other_part', 'toolchain differs in linker path, the refusal names linker sha256',
                audit=changed(linker_audit, build=build_of('hashA', toolchain_parts=tc_parts(linker_path='moved'))))
linker_negative('linker_no_parts', 'a receipt keeps no toolchain components',
                audit=changed(linker_audit, build=build_of('hashA', toolchain_parts={})))
linker_negative('linker_producer_no_parts', 'a receipt keeps no toolchain components',
                producer=changed(linker_producer, build=build_of('hashP', toolchain_parts={})))
linker_negative('linker_no_build', 'portable Build mismatch in snapshots', audit=changed(linker_audit, build={}))
linker_negative('linker_result_build', 'portable Build mismatch between result and snapshot',
                cached=changed(linker_test, portable_build='other'), fresh=changed(linker_fresh, portable_build='other'))
linker_negative('linker_runner_builds', 'portable Build mismatch (hashA != other)',
                fresh=changed(linker_fresh, portable_build='other'))
linker_negative('linker_observations', 'ordered trace observation mismatch',
                audit=changed(linker_audit, trace={'observations': list(reversed(observations))}))
linker_negative('linker_verdict', 'verdict mismatch', fresh=changed(linker_fresh, status='fail'))
linker_negative('linker_other_reason', 'names a reason other than its profile or its linker',
                cached=changed(linker_test, reason='toolchain changed (linker sha256, compiler sha256)'))
linker_negative('linker_blocked', 'profile refusal has a blocker', cached=changed(linker_test, blocked=True))

# The PATH a Windows step gives iyi where receipts cross runners: what a runner
# image brings drops out, and the system's, Visual Studio's, the SDK's and
# Git's directories stay in their order. A macOS step's keeps the system's and
# Homebrew's bin and sbin directories. Elsewhere PATH passes unchanged.
kept_dirs = ['/mingw64/bin', '/usr/bin',
             '/c/Program Files/Microsoft Visual Studio/18/Enterprise/VC/Tools/MSVC/14.52.37025/bin/HostX64/x64',
             '/c/Program Files (x86)/Windows Kits/10/bin/10.0.26100.0/x64',
             '/c/Windows/system32', '/c/WINDOWS', '/c/Program Files/Git/cmd']
# A directory a step put on PATH for this job alone, as a setup action puts its
# tool under the runner's temp: this run's own scratch directory, in bash's
# spelling, so no runner's path is written here.
job_tool_dir = os.path.join(work, 'tool', 'bin').replace('\\', '/')
if len(job_tool_dir) > 1 and job_tool_dir[1] == ':':
    job_tool_dir = '/' + job_tool_dir[0].lower() + job_tool_dir[2:]
def image_path(ruby, jdk):
    return ':'.join(kept_dirs[:3] + [f'/c/hostedtoolcache/windows/Ruby/{ruby}/x64/bin', '/c/Users/runneradmin/bin',
                                     f'/c/hostedtoolcache/windows/Java_Temurin-Hotspot_jdk/{jdk}/x64/bin',
                                     job_tool_dir, '/c/Program Files/R/R-4.6.2/bin/x64',
                                     '', '/c/hostedtoolcache/windows/Python/3.14.10/x64']
                    + kept_dirs[3:])
producer_path = image_path('3.3.13', '17.0.21-9')
pinned = run_cmd('stale-path', [producer_path])
assert pinned.returncode == 0, pinned.stdout + pinned.stderr
if sys.platform == 'win32':
    assert pinned.stdout == ':'.join(kept_dirs) + '\n', pinned.stdout
    fresh_pinned = run_cmd('stale-path', [image_path('3.3.14', '17.0.21-100000002')])
    assert fresh_pinned.stdout == pinned.stdout, fresh_pinned.stdout
elif sys.platform == 'darwin':
    # The project's Mac's first runner and its third: the first has Homebrew's
    # LLVM and Go on its PATH, and each job's Python is in its own runner's
    # temp (this run's scratch directory stands for both).
    mac_kept = ['/opt/homebrew/bin', '/opt/homebrew/bin', '/opt/homebrew/sbin', '/usr/local/bin',
                '/usr/bin', '/bin', '/usr/sbin', '/sbin']
    gnubin = '/opt/homebrew/opt/coreutils/libexec/gnubin'
    first = [os.path.join(work, 'runner1', 'py', 'bin'), gnubin, mac_kept[0], '/opt/homebrew/opt/llvm/bin',
             mac_kept[1], '/opt/homebrew/opt/llvm/bin', mac_kept[2], mac_kept[3], '/System/Cryptexes/App/usr/bin',
             *mac_kept[4:], '/usr/local/go/bin']
    third = [os.path.join(work, 'runner3', 'py', 'bin'), gnubin, mac_kept[0], mac_kept[1], mac_kept[2],
             mac_kept[3], '/System/Cryptexes/App/usr/bin', *mac_kept[4:]]
    first_pinned = run_cmd('stale-path', [':'.join(first)])
    assert first_pinned.stdout == ':'.join(mac_kept) + '\n', first_pinned.stdout
    third_pinned = run_cmd('stale-path', [':'.join(third)])
    assert third_pinned.stdout == first_pinned.stdout, third_pinned.stdout
else:
    assert pinned.stdout == producer_path + '\n', pinned.stdout

# --- 3. git-diff-check cases ---
# ALWAYS pass --changed-files FILE (empty okay) + --repo empty dir
snap_gd = os.path.join(work, 'snap_gd.json')
with open(snap_gd, 'w') as f:
    json.dump({
        'namespace': 'master',
        'records': [
            {
                'test': {'root': 'src', 'path': 'pkg/test.iyi'},
                'build': {'build': 'hash1'},
                'profile': {'fp': 'prof1'},
                'trace': {'observations': [
                    {'kind': 'file_read', 'root': 'src', 'path': 'data.txt'}
                ]}
            }
        ]
    }, f)

diff_changed = os.path.join(work, 'diff_changed.txt')
with open(diff_changed, 'w') as f:
    f.write('pkg/data.txt\n')

# Direction 1: Changed tracked input hit fails
f_gd_hit = os.path.join(work, 'gd_hit.json')
with open(f_gd_hit, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'master'}
    ]}, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_hit, '--changed-files', diff_changed, '--repo', empty_repo], 'observed changed file')

# Direction 1: Local hit substitution
f_gd_loc = os.path.join(work, 'gd_loc.json')
with open(f_gd_loc, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'local'}
    ]}, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_loc, '--changed-files', empty_diff, '--repo', empty_repo], 'local hit substitution')

# Direction 1: Namespace substitution
f_gd_ns = os.path.join(work, 'gd_ns.json')
with open(f_gd_ns, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'run:other'}
    ]}, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_ns, '--changed-files', empty_diff, '--repo', empty_repo], 'namespace substitution')

# Direction 1: A hit cannot use a receipt with a different profile.
f_gd_wrong_profile = write_fixture('gd_wrong_profile', {'tests': [
    {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'cached': True, 'reuse': 'hit',
     'source': 'master', 'profile': 'prof2'}]})
assert_negative('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_wrong_profile,
                                  '--changed-files', empty_diff, '--repo', empty_repo],
                'hit a master receipt whose profile differs')

# Direction 1: Unchanged tracked input hit passes
assert_positive('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_hit, '--changed-files', empty_diff, '--repo', empty_repo])

# Direction 2: Unchanged tracked input + equal build miss fails
f_gd_miss = os.path.join(work, 'gd_miss.json')
with open(f_gd_miss, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'reuse': 'miss', 'portable_build': 'hash1', 'profile': 'prof1', 'blocked': False}
    ]}, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_miss, '--changed-files', empty_diff, '--repo', empty_repo], 'has equal build and unchanged observed inputs but missed')

# Direction 2: Changed tracked input miss passes
assert_positive('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_miss, '--changed-files', diff_changed, '--repo', empty_repo])

# A changed lookup binding is a changed input even if its old target is unchanged.
with open(snap_gd) as f:
    binding_snapshot = json.load(f)
binding_snapshot['records'][0]['trace']['observations'] = [
    {'kind': 'path_binding', 'root': 'src', 'path': 'data.txt'}
]
snap_binding = os.path.join(work, 'snap_binding.json')
with open(snap_binding, 'w') as f:
    json.dump(binding_snapshot, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_hit, '--changed-files', diff_changed, '--repo', empty_repo], 'observed changed file')
assert_positive('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_hit, '--changed-files', empty_diff, '--repo', empty_repo])
assert_positive('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_miss, '--changed-files', diff_changed, '--repo', empty_repo])
assert_negative('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_miss, '--changed-files', empty_diff, '--repo', empty_repo], 'has equal build and unchanged observed inputs but missed')

# Retargeting an intermediate directory link also changes the binding.
binding_snapshot['records'][0]['trace']['observations'][0]['path'] = 'alias/input'
with open(snap_binding, 'w') as f:
    json.dump(binding_snapshot, f)
diff_link = os.path.join(work, 'diff_link.txt')
with open(diff_link, 'w') as f:
    f.write('pkg/alias\n')
assert_negative('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_hit, '--changed-files', diff_link, '--repo', empty_repo], 'observed changed file')
assert_positive('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_miss, '--changed-files', diff_link, '--repo', empty_repo])
with open(diff_link, 'w') as f:
    f.write('pkg/alias-other\n')
assert_positive('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_hit, '--changed-files', diff_link, '--repo', empty_repo])
assert_negative('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_miss, '--changed-files', diff_link, '--repo', empty_repo], 'has equal build and unchanged observed inputs but missed')
binding_snapshot['records'][0]['trace']['observations'][0]['path'] = 'alias-other/input'
with open(snap_binding, 'w') as f:
    json.dump(binding_snapshot, f)
with open(diff_link, 'w') as f:
    f.write('pkg/alias\n')
assert_positive('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_hit, '--changed-files', diff_link, '--repo', empty_repo])
assert_negative('git-diff-check', ['--master-snapshot', snap_binding, '--cached-json', f_gd_miss, '--changed-files', diff_link, '--repo', empty_repo], 'has equal build and unchanged observed inputs but missed')

# Direction 2: Profile changed miss passes (exclusion)
f_gd_prof = os.path.join(work, 'gd_prof.json')
with open(f_gd_prof, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'reuse': 'miss', 'portable_build': 'hash1', 'profile': 'prof2', 'blocked': False}
    ]}, f)
assert_positive('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_prof, '--changed-files', empty_diff, '--repo', empty_repo])

# Direction 2: Blocked miss passes (exclusion)
f_gd_blocked = os.path.join(work, 'gd_blocked.json')
with open(f_gd_blocked, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'reuse': 'miss', 'portable_build': 'hash1', 'profile': 'prof1', 'blocked': True}
    ]}, f)
assert_positive('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_blocked, '--changed-files', empty_diff, '--repo', empty_repo])

# Direction 2: Build changed miss passes (exclusion)
f_gd_b = os.path.join(work, 'gd_b.json')
with open(f_gd_b, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'reuse': 'miss', 'portable_build': 'hash_different', 'profile': 'prof1', 'blocked': False}
    ]}, f)
assert_positive('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_b, '--changed-files', empty_diff, '--repo', empty_repo])

# Direction 2: Not reusable miss passes (exclusion)
f_gd_nr = os.path.join(work, 'gd_nr.json')
with open(f_gd_nr, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'reuse': 'not reusable', 'reason': 'clock'}
    ]}, f)
assert_positive('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_nr, '--changed-files', empty_diff, '--repo', empty_repo])

# Duplicate identities in master snapshot
snap_gd_dup = os.path.join(work, 'snap_gd_dup.json')
with open(snap_gd_dup, 'w') as f:
    json.dump({
        'namespace': 'master',
        'records': [
            {'test': {'root': 'src', 'path': 'pkg/test.iyi'}},
            {'test': {'root': 'src', 'path': 'pkg/test.iyi'}}
        ]
    }, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_gd_dup, '--cached-json', f_gd_hit, '--changed-files', empty_diff, '--repo', empty_repo], 'duplicate test identity in master snapshot')

# Duplicate identities in cached results
f_gd_dup = os.path.join(work, 'gd_dup.json')
with open(f_gd_dup, 'w') as f:
    json.dump({'tests': [
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'master'},
        {'test': {'root': 'src', 'path': 'pkg/test.iyi'}, 'cached': True, 'reuse': 'hit', 'source': 'master'}
    ]}, f)
assert_negative('git-diff-check', ['--master-snapshot', snap_gd, '--cached-json', f_gd_dup, '--changed-files', empty_diff, '--repo', empty_repo], 'duplicate test identity in cached results')

shutil.rmtree(work, ignore_errors=True)
print('test-comparator-negatives PASSED: all comparator negative and discrimination fixtures verified.')
PYEOF
  local status=0
  "$PY" "$prog" "$REPO" || status=$?
  rm -f "$prog"
  return "$status"
}

# 9. rg9: deterministic CallPathFp across processes and preanalysed prelude
run_rg9() {
  echo "== Running RG9: CallPathFp determinism across processes and prelude preanalysis =="
  "$PY" -c "
import atexit, glob, json, os, shutil, subprocess, sys, tempfile

repo = sys.argv[1]
iyi = sys.argv[2]
work = tempfile.mkdtemp(prefix='iyi-rg9-')
atexit.register(shutil.rmtree, work, ignore_errors=True)

samples = sorted(glob.glob(os.path.join(repo, 'samples/iyi/*.iyi')))
mismatches = 0
total = 0

for p in samples:
    bname = os.path.basename(p)
    total += 1
    k1 = os.path.join(work, f'k1_{bname}.json')
    k2 = os.path.join(work, f'k2_{bname}.json')
    o1 = os.path.join(work, f'o1_{bname}')
    o2 = os.path.join(work, f'o2_{bname}')

    res1 = subprocess.run([iyi, 'build', '--stale-key', k1, '-o', o1, p], capture_output=True, text=True)
    res2 = subprocess.run([iyi, 'build', '--stale-key', k2, '-o', o2, p], capture_output=True, text=True)

    for o in (o1, o2):
        if os.path.exists(o):
            try: os.remove(o)
            except: pass

    if res1.returncode != 0 or res2.returncode != 0:
        print(f'RG9 FAILED: {bname} build exits {res1.returncode}, {res2.returncode}: {res1.stderr[-300:]} {res2.stderr[-300:]}', file=sys.stderr)
        mismatches += 1
        continue

    if not (os.path.exists(k1) and os.path.exists(k2)):
        print(f'RG9 FAILED: {bname} did not write both keys', file=sys.stderr)
        mismatches += 1
        continue

    with open(k1) as f: d1 = json.load(f)
    with open(k2) as f: d2 = json.load(f)

    for k in (k1, k2):
        try: os.remove(k)
        except: pass

    cp1 = d1.get('portable', {}).get('callpath')
    cp2 = d2.get('portable', {}).get('callpath')

    if not cp1 or cp1 != cp2:
        print(f'RG9 MISMATCH: {bname} CallPathFp: {cp1} != {cp2}', file=sys.stderr)
        mismatches += 1

if mismatches > 0 or not total:
    print(f'RG9 FAILED: {mismatches} mismatches out of {total}', file=sys.stderr)
    sys.exit(1)

print(f'RG9 PASSED: all {total} programs produced identical CallPathFp across independent processes.')
" "$REPO" "$IYI"
}

# 10. master-self-check: imports master snapshot, wipes cache to prevent pollution, and verifies diff
master_self_check() {
  local snapshot=""
  local out_json=""
  local repo_dir="$REPO"
  local tests=()

  while [ $# -gt 0 ]; do
    case "$1" in
      --snapshot) snapshot="$2"; shift 2 ;;
      --out-json) out_json="$2"; shift 2 ;;
      --repo) repo_dir="$2"; shift 2 ;;
      --) shift; tests+=("$@"); break ;;
      -*) echo "Unknown option: $1" >&2; return 1 ;;
      *) tests+=("$1"); shift ;;
    esac
  done

  if [ -z "$snapshot" ] || [ -z "$out_json" ]; then
    echo "Usage: master-self-check --snapshot <file> --out-json <file> [--repo <dir>] [tests...]" >&2
    return 1
  fi

  if [ ! -f "$snapshot" ]; then
    echo "master-self-check: no snapshot file at $snapshot; nothing to import."
    return 0
  fi

  if [ ${#tests[@]} -eq 0 ]; then
    mapfile -t tests < <(find "$repo_dir/samples/iyi" -maxdepth 1 -type f -name '*.iyi' -print | sort)
  fi

  # Wipe test cache to prevent local/run substitution pollution
  local cache_dir=""
  cache_dir="$("$IYI" env IYI_CACHE_DIR 2>/dev/null || true)"
  if [ -z "$cache_dir" ]; then
    echo "master-self-check FAILED: '$IYI env IYI_CACHE_DIR' printed nothing" >&2
    return 1
  fi
  if [ -d "$cache_dir/tests-v1" ]; then
    rm -rf "$cache_dir/tests-v1"
  fi

  local out_dir
  out_dir="$(dirname "$out_json")"
  if [ -n "$out_dir" ] && [ ! -d "$out_dir" ]; then
    mkdir -p "$out_dir"
  fi

  pinned_iyi test --cached --json \
    --import-index "master=$snapshot" \
    "${tests[@]}" > "$out_json"

  git_diff_check \
    --master-snapshot "$snapshot" \
    --cached-json "$out_json" \
    --repo "$repo_dir"
}

# 11. test-master-path: verifies producer export, mock Actions API with redirect isolation,
#                       candidate vs canonical selection, negatives, cache wipe discrimination,
#                       and empty snapshot handling.
test_master_path() {
  echo "== Running test-master-path: Actions API mock, canonical selection, and cache wipe tests =="
  if ! "$IYI" --version >/dev/null 2>&1; then
    echo "test-master-path: compiler binary not ready or executable at $IYI" >&2
    exit 1
  fi

  local work
  work="$(mktemp -d /tmp/test-master-path.XXXXXX)"
  [ "$WINDOWS" -eq 0 ] || work="$(cygpath -m "$work")"
  local clean_exit=0
  trap 'if [ "$clean_exit" -eq 1 ]; then rm -rf "$work"; else echo "Preserving test-master-path artifacts at $work" >&2; fi' RETURN

  # The program is longer than the 32,767 characters a Windows process may
  # be given as one argument string (`-c "..."` died there with "Argument
  # list too long"), so it is a file, written with the quoting a bash
  # string would have taken out.
  cat > "$work/test_master_path.py" <<'PYEOF'
import glob, hashlib, http.server, io, json, os, shutil, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

repo = sys.argv[1]
iyi = sys.argv[2]
work = sys.argv[3]
stale_ci = os.path.join(repo, 'bench/stale_ci.sh')

# 1. One table of values at the top of the harness
RUN_ID = 7777
REPO = 'iyilang/iyi'
WORKFLOW = '.github/workflows/iyi.yml'
REF = 'refs/heads/master'
LABEL = {'win32': 'x86_64-windows-msvc', 'darwin': 'aarch64-darwin'}.get(sys.platform, 'x86_64-linux-gnu')

sha_res = subprocess.run(['git', '-C', repo, 'rev-parse', 'HEAD'], capture_output=True, text=True)
if sha_res.returncode != 0 or not sha_res.stdout.strip():
    print('test-master-path FAILED: could not determine git rev-parse HEAD', file=sys.stderr)
    sys.exit(1)
SHA = sha_res.stdout.strip()
CACHE = os.path.join(work, 'shared_cache')
os.makedirs(CACHE, exist_ok=True)
CWD = repo

# Phase 1: Real producer fresh master export with CI-like environment
print('Phase 1: Real producer fresh master export with CI-like environment...')
cand_export_path = os.path.join(work, f'master-candidate-{LABEL}.json')

export_env = os.environ.copy()
export_env['IYI_CI_PRODUCER'] = '1'
export_env['GITHUB_WORKFLOW'] = 'iyi'
export_env['GITHUB_WORKFLOW_REF'] = f'{REPO}/{WORKFLOW}@{REF}'
export_env['GITHUB_SHA'] = SHA
export_env['GITHUB_REPOSITORY'] = REPO
export_env['GITHUB_REF'] = REF
export_env['GITHUB_RUN_ID'] = str(RUN_ID)
export_env['GITHUB_RUN_ATTEMPT'] = '1'
export_env['IYI_CACHE_DIR'] = CACHE

sample_file = os.path.join(repo, 'samples/iyi/hello.iyi')
if not os.path.exists(sample_file):
    samples = sorted(glob.glob(os.path.join(repo, 'samples/iyi/*.iyi')))
    sample_file = samples[0]

# The producer's export, and every run below that must hit or refuse what it
# exported, go through this script's own PATH pin, as CI's do: a run under
# another PATH misses with "link changed" and proves nothing.
pinned_iyi = [os.environ.get('STALE_BASH', 'bash'), stale_ci, 'pinned-iyi']
export_env['IYI'] = iyi
res_exp = subprocess.run(pinned_iyi + ['test', '--fresh', '--export-index', f'master={cand_export_path}', sample_file],
                         cwd=CWD, env=export_env, capture_output=True, text=True)
if res_exp.returncode != 0 or not os.path.exists(cand_export_path):
    print(f'test-master-path FAILED: producer export failed (code {res_exp.returncode}):\n{res_exp.stderr}', file=sys.stderr)
    sys.exit(1)

with open(cand_export_path, 'r', encoding='utf-8') as f:
    exp_data = json.load(f)

# Assertions per Item 2:
records = exp_data.get('records', [])
if len(records) != 1:
    print(f'test-master-path FAILED: expected exactly 1 record in export, got {len(records)}', file=sys.stderr)
    sys.exit(1)

if exp_data.get('namespace') != 'master':
    actual_ns = exp_data.get('namespace')
    print(f'test-master-path FAILED: expected namespace master, got {actual_ns}', file=sys.stderr)
    sys.exit(1)

if exp_data.get('repository') != REPO:
    actual_repo = exp_data.get('repository')
    print(f'test-master-path FAILED: expected repository {REPO}, got {actual_repo}', file=sys.stderr)
    sys.exit(1)

if exp_data.get('workflow') != WORKFLOW:
    actual_wf = exp_data.get('workflow')
    print(f'test-master-path FAILED: expected workflow {WORKFLOW}, got {actual_wf}', file=sys.stderr)
    sys.exit(1)

if exp_data.get('ref') != REF:
    actual_ref = exp_data.get('ref')
    print(f'test-master-path FAILED: expected ref {REF}, got {actual_ref}', file=sys.stderr)
    sys.exit(1)

actual_run_id = exp_data.get('producer', {}).get('run_id')
if actual_run_id != RUN_ID:
    print(f'test-master-path FAILED: expected producer.run_id {RUN_ID}, got {actual_run_id}', file=sys.stderr)
    sys.exit(1)
TARGET = exp_data.get('target')
if not TARGET:
    print('test-master-path FAILED: Phase 1 export missing target field', file=sys.stderr)
    sys.exit(1)

with open(cand_export_path, 'rb') as f:
    master_bytes = f.read()

master_sha = hashlib.sha256(master_bytes).hexdigest().lower()

# Create distinct candidate bytes
cand_data = json.loads(master_bytes.decode('utf-8'))
cand_data['producer']['job'] = 'producer-candidate-test'
cand_bytes = json.dumps(cand_data, indent=2).encode('utf-8')
cand_sha = hashlib.sha256(cand_bytes).hexdigest().lower()

# 2. Local faithful Actions API server on 127.0.0.1
print('Phase 2: Starting faithful local Actions API server...')
mode_file = os.path.join(work, 'server_mode.json')
with open(mode_file, 'w') as f:
    json.dump({'mode': 'default'}, f)

request_log = []

class ActionsApiHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_GET(self):
        request_log.append(self.path)
        with open(mode_file) as f:
            cfg = json.load(f)
        mode = cfg.get('mode', 'default')

        if self.path.startswith('/repos/'):
            auth = self.headers.get('Authorization', '')
            if not auth.startswith('Bearer '):
                self.send_response(401)
                self.end_headers()
                self.wfile.write(b'{"message":"Bad credentials"}')
                return

        if f'/actions/workflows/iyi.yml/runs' in self.path:
            if mode == 'runs_500':
                self.send_response(500)
                self.end_headers()
                self.wfile.write(b'{"message":"Internal Server Error"}')
                return
            if mode == 'no_runs':
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(b'{"total_count":0,"workflow_runs":[]}')
                return
            if mode == 'path_mismatch':
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                body = {
                    'total_count': 1,
                    'workflow_runs': [{
                        'id': RUN_ID,
                        'name': 'iyi',
                        'path': '.github/workflows/other.yml',
                        'head_branch': 'master',
                        'event': 'push',
                        'status': 'completed',
                        'conclusion': 'success',
                        'repository': {'id': 12345, 'full_name': REPO}
                    }]
                }
                self.wfile.write(json.dumps(body).encode('utf-8'))
                return

            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            body = {
                'total_count': 1,
                'workflow_runs': [{
                    'id': RUN_ID,
                    'name': 'iyi',
                    'path': WORKFLOW,
                    'head_branch': 'master',
                    'event': 'push',
                    'status': 'completed',
                    'conclusion': 'success',
                    'repository': {'id': 12345, 'full_name': REPO}
                }]
            }
            self.wfile.write(json.dumps(body).encode('utf-8'))
            return

        if f'/actions/runs/{RUN_ID}/artifacts' in self.path:
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()

            if mode == 'empty':
                empty_sha_val = cfg.get('empty_sha', '')
                empty_size = cfg.get('empty_size', 0)
                body = {
                    'total_count': 1,
                    'artifacts': [{
                        'id': 3001,
                        'name': f'master-{LABEL}.json',
                        'size_in_bytes': empty_size,
                        'expired': False,
                        'digest': f'sha256:{empty_sha_val}'
                    }]
                }
            elif mode == 'candidate_only':
                body = {
                    'total_count': 1,
                    'artifacts': [{
                        'id': 2001,
                        'name': f'master-candidate-{LABEL}.json',
                        'size_in_bytes': len(cand_bytes),
                        'expired': False,
                        'digest': f'sha256:{cand_sha}'
                    }]
                }
            elif mode == 'missing_digest':
                body = {
                    'total_count': 1,
                    'artifacts': [{
                        'id': 2002,
                        'name': f'master-{LABEL}.json',
                        'size_in_bytes': len(master_bytes),
                        'expired': False,
                        'digest': ''
                    }]
                }
            elif mode == 'wrong_digest':
                body = {
                    'total_count': 1,
                    'artifacts': [{
                        'id': 2002,
                        'name': f'master-{LABEL}.json',
                        'size_in_bytes': len(master_bytes),
                        'expired': False,
                        'digest': 'sha256:0000000000000000000000000000000000000000000000000000000000000000'
                    }]
                }
            elif mode == 'two_exact':
                body = {
                    'total_count': 2,
                    'artifacts': [
                        {
                            'id': 2002,
                            'name': f'master-{LABEL}.json',
                            'size_in_bytes': len(master_bytes),
                            'expired': False,
                            'digest': f'sha256:{master_sha}'
                        },
                        {
                            'id': 2003,
                            'name': f'master-{LABEL}.json',
                            'size_in_bytes': len(master_bytes),
                            'expired': False,
                            'digest': f'sha256:{master_sha}'
                        }
                    ]
                }
            else:
                body = {
                    'total_count': 2,
                    'artifacts': [
                        {
                            'id': 2001,
                            'name': f'master-candidate-{LABEL}.json',
                            'size_in_bytes': len(cand_bytes),
                            'expired': False,
                            'digest': f'sha256:{cand_sha}'
                        },
                        {
                            'id': 2002,
                            'name': f'master-{LABEL}.json',
                            'size_in_bytes': len(master_bytes),
                            'expired': False,
                            'digest': f'sha256:{master_sha}'
                        }
                    ]
                }
            self.wfile.write(json.dumps(body).encode('utf-8'))
            return

        if '/actions/artifacts/' in self.path and self.path.endswith('/zip'):
            parts = self.path.split('/')
            art_id = parts[-2]
            loc = f'http://127.0.0.1:{server.server_port}/blob/{art_id}'
            self.send_response(302)
            self.send_header('Location', loc)
            self.end_headers()
            return

        if self.path.startswith('/blob/'):
            if 'Authorization' in self.headers:
                self.send_response(401)
                self.end_headers()
                self.wfile.write(b'{"error":"Authorization header forbidden on blob URL"}')
                return

            if mode == 'zip_payload':
                self.send_response(200)
                self.send_header('Content-Type', 'application/zip')
                self.end_headers()
                self.wfile.write(b'PK\x03\x04mockziparchivepayloadcontent')
                return

            art_id = self.path.split('/')[-1]
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            if art_id == '2001':
                self.wfile.write(cand_bytes)
            elif art_id == '3001':
                empty_file = os.path.join(work, 'empty.json')
                with open(empty_file, 'rb') as ef:
                    self.wfile.write(ef.read())
            else:
                self.wfile.write(master_bytes)
            return

        self.send_response(404)
        self.end_headers()

server = http.server.HTTPServer(('127.0.0.1', 0), ActionsApiHandler)
server_thread = threading.Thread(target=server.serve_forever)
server_thread.daemon = True
server_thread.start()
port = server.server_port
api_url = f'http://127.0.0.1:{port}'
print(f'Actions API mock listening on {api_url}')

try:
    # 3. Behavioral proof: Authorization header forwarded to blob results in 401
    print('Phase 3: Proving blob endpoint rejects Authorization header (behavioral proof)...')
    req_blob_auth = urllib.request.Request(f'{api_url}/blob/2002', headers={'Authorization': 'Bearer test'})
    try:
        urllib.request.urlopen(req_blob_auth)
        print('test-master-path FAILED: blob endpoint accepted Authorization header', file=sys.stderr)
        sys.exit(1)
    except urllib.error.HTTPError as e:
        if e.code != 401:
            print(f'test-master-path FAILED: blob endpoint returned {e.code}, expected 401', file=sys.stderr)
            sys.exit(1)
        print('Behavioral proof PASSED: blob endpoint correctly returns 401 if Authorization is sent.')

    # 4. Happy path: fetch-master with candidate before master in artifact listing
    print('Phase 4: Running fetch-master happy path (candidate before master in listings)...')
    fetched_out = os.path.join(work, f'fetched-master-{LABEL}.json')
    fetch_env = os.environ.copy()
    fetch_env['GITHUB_API_URL'] = api_url

    res_fetch = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master',
                                '--out', fetched_out,
                                '--target', LABEL,
                                '--repo', REPO,
                                '--token', 'mock-token-xyz'],
                               cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res_fetch.returncode != 0:
        print(f'test-master-path FAILED: fetch-master returned {res_fetch.returncode}:\n{res_fetch.stderr}', file=sys.stderr)
        sys.exit(1)

    if not os.path.exists(fetched_out):
        print('test-master-path FAILED: fetch-master did not write output file', file=sys.stderr)
        sys.exit(1)

    with open(fetched_out, 'rb') as f:
        fetched_bytes = f.read()

    if fetched_bytes != master_bytes:
        print('test-master-path FAILED: fetched bytes do not match canonical master bytes (candidate was selected!)', file=sys.stderr)
        sys.exit(1)

    sidecar_file = f'{fetched_out}.provenance.json'
    if not os.path.exists(sidecar_file):
        print('test-master-path FAILED: fetch-master did not write provenance sidecar', file=sys.stderr)
        sys.exit(1)

    with open(sidecar_file) as f:
        sidecar_data = json.load(f)

    if sidecar_data.get('sha256') != master_sha or sidecar_data.get('run_id') != RUN_ID or sidecar_data.get('workflow') != WORKFLOW:
        print(f'test-master-path FAILED: sidecar metadata incorrect: {sidecar_data}', file=sys.stderr)
        sys.exit(1)

    # Item 3: Assert exact paths recorded in request_log
    expected_p1 = f'/repos/{REPO}/actions/workflows/iyi.yml/runs?branch=master&event=push&status=completed&per_page=1'
    expected_p2 = f'/repos/{REPO}/actions/runs/{RUN_ID}/artifacts?name=master-{LABEL}.json&per_page=100'
    expected_p3 = '/actions/artifacts/2002/zip'

    if expected_p1 not in request_log:
        print(f'test-master-path FAILED: expected request {expected_p1} not in request_log: {request_log}', file=sys.stderr)
        sys.exit(1)
    if expected_p2 not in request_log:
        print(f'test-master-path FAILED: expected request {expected_p2} not in request_log: {request_log}', file=sys.stderr)
        sys.exit(1)
    if not any(expected_p3 in p for p in request_log):
        print(f'test-master-path FAILED: expected request {expected_p3} not in request_log: {request_log}', file=sys.stderr)
        sys.exit(1)

    print('fetch-master happy path PASSED: exact canonical master downloaded and sidecar verified.')

    # 5. Negative tests per Item 7
    print('Phase 5: Running negative tests...')

    # 5.1 candidate_only -> exit 0, 'valid absent', no file
    with open(mode_file, 'w') as f: json.dump({'mode': 'candidate_only'}, f)
    cand_only_out = os.path.join(work, 'cand-only.json')
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', cand_only_out, '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 0 or 'valid absent' not in (res.stdout + res.stderr) or os.path.exists(cand_only_out):
        print(f'test-master-path FAILED: candidate_only negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.2 no_runs -> exit 0, 'no completed master push run found', no file
    with open(mode_file, 'w') as f: json.dump({'mode': 'no_runs'}, f)
    no_runs_out = os.path.join(work, 'no-runs.json')
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', no_runs_out, '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 0 or 'no completed master push run found' not in (res.stdout + res.stderr) or os.path.exists(no_runs_out):
        print(f'test-master-path FAILED: no_runs negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.3 path_mismatch -> exit 1, 'run path'
    with open(mode_file, 'w') as f: json.dump({'mode': 'path_mismatch'}, f)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, 'pm.json'), '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 1 or 'run path' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: path_mismatch negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.4 missing digest -> exit 1, 'has no digest'
    with open(mode_file, 'w') as f: json.dump({'mode': 'missing_digest'}, f)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, 'md.json'), '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 1 or 'has no digest' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: missing_digest negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.5 wrong digest -> exit 1, 'sha256 mismatch'
    with open(mode_file, 'w') as f: json.dump({'mode': 'wrong_digest'}, f)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, 'wd.json'), '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 1 or 'sha256 mismatch' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: wrong_digest negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.6 zip payload -> exit 1, 'received ZIP payload'
    with open(mode_file, 'w') as f: json.dump({'mode': 'zip_payload'}, f)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, 'zip.json'), '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 1 or 'received ZIP payload' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: zip_payload negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.7 two exact matches -> exit 1, 'multiple (2) artifacts'
    with open(mode_file, 'w') as f: json.dump({'mode': 'two_exact'}, f)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, 'two.json'), '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 1 or 'multiple (2) artifacts' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: two_exact negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.8 runs endpoint 500 -> exit 1, 'query runs failed'
    with open(mode_file, 'w') as f: json.dump({'mode': 'runs_500'}, f)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, '500.json'), '--target', LABEL, '--repo', REPO, '--token', 'mock-token-xyz'], cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res.returncode != 1 or 'query runs failed' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: runs_500 negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    # 5.9 no token -> exit 1, 'token is required'
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master', '--out', os.path.join(work, 'notoken.json'), '--target', LABEL, '--repo', REPO, '--token', ''], cwd=CWD, env={k: v for k, v in fetch_env.items() if 'TOKEN' not in k}, capture_output=True, text=True)
    if res.returncode != 1 or 'token is required' not in (res.stdout + res.stderr):
        print(f'test-master-path FAILED: no_token negative check failed (code {res.returncode}):\n{res.stdout}\n{res.stderr}', file=sys.stderr)
        sys.exit(1)

    print('Phase 5 PASSED: all 9 negative checks returned expected exit code and specific messages.')

    # 6. Cache wipe & pollution test with master-self-check
    print('Phase 6: Verifying cache wipe discrimination in master-self-check...')
    with open(mode_file, 'w') as f:
        json.dump({'mode': 'default'}, f)

    phase6_master = os.path.join(work, f'phase6-master-{LABEL}.json')
    res_p6_fetch = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master',
                                   '--out', phase6_master,
                                   '--target', LABEL,
                                   '--repo', REPO,
                                   '--token', 'mock-token-xyz'],
                                  cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res_p6_fetch.returncode != 0:
        print(f'test-master-path FAILED: Phase 6 fetch-master failed (code {res_p6_fetch.returncode}):\n{res_p6_fetch.stderr}', file=sys.stderr)
        sys.exit(1)

    test_env = os.environ.copy()
    test_env['IYI_CACHE_DIR'] = CACHE
    test_env['IYI'] = iyi

    # 6.1 Pollute cache with fresh run
    res_fresh = subprocess.run([iyi, 'test', '--fresh', sample_file],
                               cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_fresh.returncode != 0:
        print(f'test-master-path FAILED: fresh test run failed to populate cache (code {res_fresh.returncode}):\n{res_fresh.stderr}', file=sys.stderr)
        sys.exit(1)

    # 6.2 Run without the wipe: require non-empty test list, every test cached with source=='local', git-diff-check exits 1 with 'local hit substitution'
    res_unwiped = subprocess.run([iyi, 'test', '--cached', '--json',
                                  '--import-index', f'master={phase6_master}',
                                  sample_file],
                                 cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_unwiped.returncode != 0:
        print(f'test-master-path FAILED: unwiped cached test run failed (code {res_unwiped.returncode}):\n{res_unwiped.stderr}', file=sys.stderr)
        sys.exit(1)

    try:
        unwiped_data = json.loads(res_unwiped.stdout)
    except Exception as e:
        print(f'test-master-path FAILED: could not parse unwiped test JSON ({e}):\nSTDOUT:\n{res_unwiped.stdout}\nSTDERR:\n{res_unwiped.stderr}', file=sys.stderr)
        sys.exit(1)

    unwiped_tests = unwiped_data.get('tests', [])
    if len(unwiped_tests) == 0:
        print('test-master-path FAILED: expected non-empty test list in 6.2', file=sys.stderr)
        sys.exit(1)

    if any(not t.get('cached') or t.get('source') != 'local' for t in unwiped_tests):
        print(f'test-master-path FAILED: expected every test in 6.2 to be cached with source==local, got: {unwiped_tests}', file=sys.stderr)
        sys.exit(1)

    unwiped_json_path = os.path.join(work, 'unwiped.json')
    with open(unwiped_json_path, 'w', encoding='utf-8') as f:
        f.write(res_unwiped.stdout)

    res_gdc = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'git-diff-check',
                              '--master-snapshot', phase6_master,
                              '--cached-json', unwiped_json_path,
                              '--repo', CWD],
                             cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_gdc.returncode != 1 or 'local hit substitution' not in (res_gdc.stdout + res_gdc.stderr):
        print(f'test-master-path FAILED: git-diff-check without wipe expected exit 1 with local hit substitution, got code {res_gdc.returncode}:\n{res_gdc.stdout}\n{res_gdc.stderr}', file=sys.stderr)
        sys.exit(1)

    print('6.2 PASSED: unwiped run correctly caught as local hit substitution.')

    # 6.3 With master-self-check (which performs cache wipe before importing):
    check_out = os.path.join(work, 'check-out.json')
    res_check = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'master-self-check',
                                '--snapshot', phase6_master,
                                '--out-json', check_out,
                                '--repo', CWD,
                                sample_file],
                               cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_check.returncode != 0:
        print(f'test-master-path FAILED: master-self-check failed (code {res_check.returncode}):\n{res_check.stderr}', file=sys.stderr)
        sys.exit(1)

    with open(check_out) as f:
        check_data = json.load(f)

    check_tests = check_data.get('tests', [])
    if len(check_tests) == 0:
        print('test-master-path FAILED: expected at least one test in 6.3 check-out.json', file=sys.stderr)
        sys.exit(1)

    if any(not t.get('cached') or t.get('source') != 'master' for t in check_tests):
        print(f'test-master-path FAILED: expected every test in 6.3 to be cached with source==master, got: {check_tests}', file=sys.stderr)
        sys.exit(1)

    print('6.3 PASSED: master-self-check wiped local cache and hit master snapshot.')

    # 7. Empty snapshot tests per Item 6
    print('Phase 7: Testing empty snapshot handling, RG6 wholesale replacement, and refusal of forged run_id...')
    empty_out = os.path.join(work, 'empty.json')
    res_empty_create = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'empty-snapshot',
                                       '--from', cand_export_path,
                                       '--out', empty_out],
                                      cwd=CWD, capture_output=True, text=True)
    if res_empty_create.returncode != 0:
        print(f'test-master-path FAILED: empty-snapshot --from failed (code {res_empty_create.returncode}):\n{res_empty_create.stderr}', file=sys.stderr)
        sys.exit(1)

    with open(empty_out, 'r', encoding='utf-8') as f:
        empty_data = json.load(f)

    for field in ('format', 'version', 'namespace', 'repository', 'workflow', 'ref', 'target'):
        if empty_data.get(field) != exp_data.get(field):
            print(f'test-master-path FAILED: empty snapshot {field} ({empty_data.get(field)}) != export ({exp_data.get(field)})', file=sys.stderr)
            sys.exit(1)

    if empty_data.get('producer') != exp_data.get('producer'):
        print(f'test-master-path FAILED: empty snapshot producer != export producer', file=sys.stderr)
        sys.exit(1)

    if len(empty_data.get('records', [])) != 0:
        actual_recs = empty_data.get('records')
        print(f'test-master-path FAILED: empty snapshot records not empty: {actual_recs}', file=sys.stderr)
        sys.exit(1)

    with open(empty_out, 'rb') as f:
        empty_bytes = f.read()
    empty_sha = hashlib.sha256(empty_bytes).hexdigest().lower()

    # Serve it in empty mode, then fetch-master it
    with open(mode_file, 'w') as f:
        json.dump({'mode': 'empty', 'empty_sha': empty_sha, 'empty_size': len(empty_bytes)}, f)

    phase7_fetched = os.path.join(work, f'phase7-fetched-master-{LABEL}.json')
    res_p7_fetch = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'fetch-master',
                                   '--out', phase7_fetched,
                                   '--target', LABEL,
                                   '--repo', REPO,
                                   '--token', 'mock-token-xyz'],
                                  cwd=CWD, env=fetch_env, capture_output=True, text=True)
    if res_p7_fetch.returncode != 0:
        print(f'test-master-path FAILED: Phase 7 fetch-master failed (code {res_p7_fetch.returncode}):\n{res_p7_fetch.stderr}', file=sys.stderr)
        sys.exit(1)

    p7_sidecar = f'{phase7_fetched}.provenance.json'
    if not os.path.exists(p7_sidecar):
        print('test-master-path FAILED: Phase 7 fetch-master did not write sidecar', file=sys.stderr)
        sys.exit(1)

    with open(p7_sidecar) as f:
        p7_sidecar_data = json.load(f)

    if p7_sidecar_data.get('run_id') != RUN_ID:
        print(f'test-master-path FAILED: Phase 7 sidecar run_id != {RUN_ID}: {p7_sidecar_data}', file=sys.stderr)
        sys.exit(1)

    # 7.1: wipe, import populated master, require a master hit
    cache_tests_v1 = os.path.join(CACHE, 'tests-v1')
    if os.path.exists(cache_tests_v1):
        shutil.rmtree(cache_tests_v1)

    res_p7_pop = subprocess.run(pinned_iyi + ['test', '--cached', '--json',
                                 '--import-index', f'master={phase6_master}',
                                 sample_file],
                                cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_p7_pop.returncode != 0:
        print(f'test-master-path FAILED: Phase 7 populate master import failed (code {res_p7_pop.returncode}):\n{res_p7_pop.stderr}', file=sys.stderr)
        sys.exit(1)

    try:
        p7_pop_data = json.loads(res_p7_pop.stdout)
    except Exception as e:
        print(f'test-master-path FAILED: could not parse Phase 7 populate JSON ({e}):\nSTDOUT:\n{res_p7_pop.stdout}\nSTDERR:\n{res_p7_pop.stderr}', file=sys.stderr)
        sys.exit(1)

    pop_hits = [t for t in p7_pop_data.get('tests', []) if t.get('cached') and t.get('source') == 'master']
    if len(pop_hits) == 0:
        print(f'test-master-path FAILED: expected cached hit from master in Phase 7 step 1, got: {p7_pop_data}', file=sys.stderr)
        sys.exit(1)

    # 7.2: import the fetched empty snapshot into the SAME cache, require exit 0, cached 0 and no test with source master
    res_empty_test = subprocess.run(pinned_iyi + ['test', '--cached', '--json',
                                     '--import-index', f'master={phase7_fetched}',
                                     sample_file],
                                    cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_empty_test.returncode != 0:
        print(f'test-master-path FAILED: empty snapshot test run failed (code {res_empty_test.returncode}):\n{res_empty_test.stderr}', file=sys.stderr)
        sys.exit(1)

    try:
        empty_test_data = json.loads(res_empty_test.stdout)
    except Exception as e:
        print(f'test-master-path FAILED: could not parse empty snapshot test JSON ({e}):\nSTDOUT:\n{res_empty_test.stdout}\nSTDERR:\n{res_empty_test.stderr}', file=sys.stderr)
        sys.exit(1)

    hits = [t for t in empty_test_data.get('tests', []) if t.get('cached')]
    if len(hits) != 0:
        print(f'test-master-path FAILED: empty snapshot should have 0 cached hits (RG6 wholesale replacement), got {len(hits)}', file=sys.stderr)
        sys.exit(1)

    master_sources = [t for t in empty_test_data.get('tests', []) if t.get('source') == 'master']
    if len(master_sources) != 0:
        print(f'test-master-path FAILED: empty snapshot failed mutation check: found tests with source master: {master_sources}', file=sys.stderr)
        sys.exit(1)

    # Negatives per Item 6:
    # 1. empty-snapshot with no --from exits 1
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'empty-snapshot', '--out', os.path.join(work, 'nofrom.json')],
                         cwd=CWD, capture_output=True, text=True)
    if res.returncode != 1 or '--from is required' not in (res.stderr + res.stdout):
        print(f'test-master-path FAILED: empty-snapshot with no --from should exit 1 with "--from is required", got {res.returncode}:\n{res.stderr}\n{res.stdout}', file=sys.stderr)
        sys.exit(1)

    # 2. --from a copy with namespace run:7777 exits 1
    bad_ns_file = os.path.join(work, 'bad_ns.json')
    bad_ns_data = dict(exp_data)
    bad_ns_data['namespace'] = f'run:{RUN_ID}'
    with open(bad_ns_file, 'w', encoding='utf-8') as f:
        json.dump(bad_ns_data, f, indent=2)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'empty-snapshot', '--from', bad_ns_file, '--out', os.path.join(work, 'out_bad_ns.json')],
                         cwd=CWD, capture_output=True, text=True)
    if res.returncode != 1 or 'namespace must be' not in (res.stderr + res.stdout):
        print(f'test-master-path FAILED: empty-snapshot with namespace run:7777 should exit 1 with "namespace must be", got {res.returncode}:\n{res.stderr}\n{res.stdout}', file=sys.stderr)
        sys.exit(1)

    # 3. --from a copy with run_id 0 exits 1
    bad_rid_file = os.path.join(work, 'bad_rid.json')
    bad_rid_data = json.loads(json.dumps(exp_data))
    bad_rid_data['producer']['run_id'] = 0
    with open(bad_rid_file, 'w', encoding='utf-8') as f:
        json.dump(bad_rid_data, f, indent=2)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'empty-snapshot', '--from', bad_rid_file, '--out', os.path.join(work, 'out_bad_rid.json')],
                         cwd=CWD, capture_output=True, text=True)
    if res.returncode != 1 or 'run_id must be a positive integer' not in (res.stderr + res.stdout):
        print(f'test-master-path FAILED: empty-snapshot with producer.run_id 0 should exit 1 with "run_id must be a positive integer", got {res.returncode}:\n{res.stderr}\n{res.stdout}', file=sys.stderr)
        sys.exit(1)

    # 4. --from a copy with target deleted exits 1
    bad_target_file = os.path.join(work, 'bad_target.json')
    bad_target_data = json.loads(json.dumps(exp_data))
    del bad_target_data['target']
    with open(bad_target_file, 'w', encoding='utf-8') as f:
        json.dump(bad_target_data, f, indent=2)
    res = subprocess.run([os.environ.get('STALE_BASH', 'bash'), stale_ci, 'empty-snapshot', '--from', bad_target_file, '--out', os.path.join(work, 'out_bad_target.json')],
                         cwd=CWD, capture_output=True, text=True)
    if res.returncode != 1 or 'missing target' not in (res.stderr + res.stdout):
        print(f'test-master-path FAILED: empty-snapshot with missing target should exit 1 with "missing target", got {res.returncode}:\n{res.stderr}\n{res.stdout}', file=sys.stderr)
        sys.exit(1)

    # 5. Forged run_id import refusal:
    forged_file = os.path.join(work, f'forged-master-{LABEL}.json')
    with open(phase7_fetched, 'r', encoding='utf-8') as f:
        forged_data = json.load(f)
    forged_data['producer']['run_id'] = 4444
    forged_bytes = json.dumps(forged_data, indent=2).encode('utf-8')
    with open(forged_file, 'wb') as f:
        f.write(forged_bytes)
    forged_sha = hashlib.sha256(forged_bytes).hexdigest().lower()

    forged_sidecar = f'{forged_file}.provenance.json'
    sidecar_copy = dict(p7_sidecar_data)
    sidecar_copy['sha256'] = forged_sha
    sidecar_copy['run_id'] = RUN_ID
    with open(forged_sidecar, 'w', encoding='utf-8') as f:
        json.dump(sidecar_copy, f, indent=2)

    res_forged = subprocess.run(pinned_iyi + ['test', '--cached', '--json',
                                 '--import-index', f'master={forged_file}',
                                 sample_file],
                                cwd=CWD, env=test_env, capture_output=True, text=True)
    if res_forged.returncode == 0:
        print('test-master-path FAILED: forged producer.run_id 4444 != sidecar run_id 7777 should fail import', file=sys.stderr)
        sys.exit(1)

    expected_forged_msg = f'forged run metadata: producer run_id 4444 != sidecar run_id {RUN_ID}'
    if expected_forged_msg not in (res_forged.stderr + res_forged.stdout):
        print(f'test-master-path FAILED: expected error message "{expected_forged_msg}", got:\n{res_forged.stderr}\n{res_forged.stdout}', file=sys.stderr)
        sys.exit(1)

    print(f'Forged run metadata refusal PASSED ("{expected_forged_msg}").')
    print('All test-master-path tests completed successfully.')
finally:
    server.shutdown()
PYEOF
  "$PY" "$work/test_master_path.py" "$REPO" "$IYI" "$work"

  clean_exit=1
  echo "test-master-path PASSED."
}

# Main command dispatcher
COMMAND="${1:-help}"
shift || true

case "$COMMAND" in
  assert-export-env)
    assert_export_env "$@"
    ;;
  empty-snapshot)
    empty_snapshot "$@"
    ;;
  assert-hits)
    assert_hits "$@"
    ;;
  shadow-audit)
    shadow_audit "$@"
    ;;
  test-planted-hidden-read)
    test_planted_hidden_read "$@"
    ;;
  test-comparator-negatives)
    test_comparator_negatives "$@"
    ;;
  fetch-master)
    fetch_master "$@"
    ;;
  git-diff-check)
    git_diff_check "$@"
    ;;
  rg9)
    run_rg9 "$@"
    ;;
  master-self-check)
    master_self_check "$@"
    ;;
  test-master-path)
    test_master_path "$@"
    ;;
  test-offline-pebble)
    bash "$REPO/bench/test_offline_pebble.sh" "$@"
    ;;
  test-offline-vectors)
    bash "$REPO/bench/test_offline_vectors.sh" "$@"
    ;;
  stale-path)
    stale_path "$@"
    ;;
  pinned-iyi)
    pinned_iyi "$@"
    ;;
  help|--help|-h)
    echo "Usage: $0 <command> [options]"
    echo "Commands:"
    echo "  fetch-master                Download master snapshot through Actions API"
    echo "  assert-export-env           Verify export step environment has no secrets"
    echo "  assert-hits                 Require cache hits, or explicit profile refusals"
  echo "  test-comparator-negatives   Verify negative comparator fixtures for CI checks"
  echo "  test-planted-hidden-read    Prove shadow audit detects unobserved reads (row 24)"
  echo "  git-diff-check              Verify run observations against git diff"
    echo "  empty-snapshot              Generate an empty snapshot for disagreement (RG6)"
    echo "  rg9                         Run RG9 deterministic CallPathFp check"
    echo "  master-self-check           Import master snapshot and verify against git diff"
    echo "  test-master-path            Verify master snapshot export, API fetch, and self-check"
    echo "  stale-path [LIST]           The PATH a Windows or macOS step gives iyi where receipts cross runners"
    echo "  pinned-iyi ARGS...          Run \$IYI ARGS under that PATH"
    echo "  test-offline-pebble         Verify offline Pebble dependency acquisition gate"
    echo "  test-offline-vectors        Verify offline vector intake gate and controls"
    ;;
  *)
    echo "Unknown command: $COMMAND" >&2
    exit 1
    ;;
esac

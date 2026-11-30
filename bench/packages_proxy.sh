#!/usr/bin/env bash
# Offline proxy and checksum-log integration gate. The only signing key below
# is a deterministic test key, never used by staging or production.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$ROOT/.build/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_TERMINAL_PROMPT=0
printf '[commit]\n gpgsign = false\n[tag]\n gpgsign = false\n' > "$GIT_CONFIG_GLOBAL"
export IYI_MOD_MIRROR="$WORK/mirror" IYI_SUMDB=off
mkdir -p "$WORK/mirror/example.test/user" "$WORK/work" "$WORK/proxy" "$WORK/app"
printf 'module example.test/user/app\n' > "$WORK/app/iyi.mod"
cd "$WORK/app"

fixture() {
  local name="$1" module="$2" tag="$3" dir="$WORK/work/$1"
  mkdir -p "$dir"
  git init -q "$dir"
  git -C "$dir" config user.name Fixture
  git -C "$dir" config user.email fixture@example.test
  printf 'module %s\n' "$module" > "$dir/iyi.mod"
  printf 'module %s\n\npub def value : Int32\n  7\nend\n' "$name" > "$dir/$name.iyi"
  case "$name" in
    crlf) printf 'line one\r\nline two\r\n' > "$dir/bytes.txt" ;;
    link) printf 'link target\n' > "$dir/real.txt"; ln -s real.txt "$dir/link.txt" ;;
  esac
  git -C "$dir" add -A
  git -C "$dir" commit -qm fixture
  if [ -n "$tag" ]; then git -C "$dir" tag "$tag"; fi
  git clone -q --bare "$dir" "$WORK/mirror/example.test/user/$name"
}
fixture plain example.test/user/plain v1.2.3
fixture crlf example.test/user/crlf v1.2.3
fixture link example.test/user/link v1.2.3
fixture major example.test/user/major/v2 v2.0.0
fixture pseudo example.test/user/pseudo ''
sha="$(git -C "$WORK/work/pseudo" rev-parse HEAD)"
stamp="$(git -C "$WORK/work/pseudo" show -s --format=%ct "$sha" | python3 -c 'import datetime,sys;print(datetime.datetime.fromtimestamp(int(sys.stdin.read()),datetime.timezone.utc).strftime("%Y%m%d%H%M%S"))')"
pseudo="v0.0.0-${stamp}-${sha:0:12}"

for item in "plain@v1.2.3" "crlf@v1.2.3" "link@v1.2.3" "major/v2@v2.0.0" "pseudo@$pseudo"; do
  module="example.test/user/${item%@*}"; version="${item#*@}"
  export IYI_CACHE_DIR="$WORK/direct" IYI_PROXY=direct
  rm -f iyi.sum
  "$IYI" mod download -json "$module@$version" > "$WORK/direct.json"
  if [ "$item" = "plain@v1.2.3" ]; then cp "$WORK/direct.json" "$WORK/plain.json"; fi
  src="$WORK/direct/mod/cache/download/$module/@v"
  mkdir -p "$WORK/proxy/$module/@v"
  cp "$src/$version.info" "$src/$version.mod" "$src/$version.zip" "$WORK/proxy/$module/@v/"
  if [ "${item%@*}" != pseudo ]; then
    printf '%s\n' "$version" > "$WORK/proxy/$module/@v/list"
    cp "$src/$version.info" "$WORK/proxy/$module/@latest"
  fi
  cp iyi.sum "$WORK/expected.sum"
  rm -f iyi.sum
  export IYI_CACHE_DIR="$WORK/proxy-cache" IYI_PROXY="file://$WORK/proxy"
  "$IYI" mod download -json "$module@$version" > "$WORK/proxy.json"
  cmp "$WORK/expected.sum" iyi.sum
  python3 - "$WORK/direct.json" "$WORK/proxy.json" <<'PY'
import json, sys
a,b=(json.load(open(p)) for p in sys.argv[1:])
assert (a['Sum'],a['ModSum']) == (b['Sum'],b['ModSum'])
PY
  echo "ok: direct and proxy hashes agree for $item"
done

# A modified archive with correct ZIP CRC still has a different h2.
module=example.test/user/plain; version=v1.2.3
cp "$WORK/proxy/$module/@v/$version.zip" "$WORK/original.zip"
python3 - "$WORK/proxy/$module/@v/$version.zip" <<'PY'
import sys,zipfile
p=sys.argv[1]
with zipfile.ZipFile(p) as z: files={n:z.read(n) for n in z.namelist()}
name=next(n for n in files if n.endswith('/plain.iyi'))
files[name]+=b'\n# changed\n'
with zipfile.ZipFile(p,'w',compression=zipfile.ZIP_STORED) as z:
    for n,b in files.items(): z.writestr(n,b)
PY
export IYI_PROXY="file://$WORK/proxy" IYI_CACHE_DIR="$WORK/tampered"
cp "$WORK/direct/mod/cache/download/$module/@v/$version.mod" /dev/null
printf 'module example.test/user/app\nrequire %s %s\n' "$module" "$version" > iyi.mod
cp "$WORK/expected.sum" "$WORK/unrelated.sum"
# The first module's original sums are recorded from its direct checkout.
IYI_CACHE_DIR="$WORK/direct" IYI_PROXY=direct "$IYI" mod download -json "$module@$version" > /dev/null
cp iyi.sum "$WORK/locked.sum"
if "$IYI" mod verify > /dev/null 2>&1; then :; fi
if "$IYI" get "$module@$version" > "$WORK/tamper.log" 2>&1; then echo 'FAIL: tampered archive accepted' >&2; exit 1; fi
cmp "$WORK/locked.sum" iyi.sum
python3 - "$WORK/tamper.log" <<'PY'
import re,sys
s=open(sys.argv[1]).read(); assert len(set(re.findall(r'h2:[0-9a-f]{64}',s)))>=2,s
PY
rm -f iyi.sum
IYI_CACHE_DIR="$WORK/tampered-no-lock" IYI_SUMDB=off "$IYI" get "$module@$version" > /dev/null
echo 'ok: without a prior hash, the modified tree is accepted'
mv "$WORK/original.zip" "$WORK/proxy/$module/@v/$version.zip"
echo 'ok: tampered archive refused with both hashes'

# The archive root is not permission to write outside the module directory.
cp "$WORK/proxy/$module/@v/$version.zip" "$WORK/safe.zip"
python3 - "$WORK/proxy/$module/@v/$version.zip" "$module" "$version" <<'PY'
import sys,zipfile
p,path,version=sys.argv[1:]
with zipfile.ZipFile(p,'w',compression=zipfile.ZIP_STORED) as z:
    z.writestr(f'{path}@{version}/../escape',b'unsafe')
PY
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
if IYI_CACHE_DIR="$WORK/slip" IYI_SUMDB=off "$IYI" get "$module@$version" > "$WORK/slip.log" 2>&1; then
  echo 'FAIL: unsafe archive path accepted' >&2; exit 1
fi
grep -q 'zip: unsafe path' "$WORK/slip.log"
mv "$WORK/safe.zip" "$WORK/proxy/$module/@v/$version.zip"
echo 'ok: archive path traversal refused'

# Make a single-record transparency log with an RFC 8032 test key. The
# openssl subprocess signs only this disposable fixture, never staging data.
python3 - "$WORK" <<'PY'
import base64, hashlib, json, pathlib, subprocess, sys
w=pathlib.Path(sys.argv[1]); entry=json.loads((w/'plain.json').read_text())
name='sum.test'; path=entry['Path']; version=entry['Version']
key=w/'test-key.der'; key.write_bytes(bytes.fromhex('302e020100300506032b657004220420')+bytes(range(32)))
pub=subprocess.check_output(['openssl','pkey','-inform','DER','-in',str(key),'-pubout','-outform','DER'])[-32:]
encoded=b'\x01'+pub
kid=hashlib.sha256(name.encode()+b'\n'+encoded).digest()[:4]
verifier=name+'+'+kid.hex()+'+'+base64.b64encode(encoded).decode()
(w/'verifier').write_text(verifier)
for label, wrong in [('good',False),('bad',True)]:
    tree=entry['Sum'] if not wrong else 'h2:'+('0'*64)
    record=f'{path} {version} {tree}\n{path} {version}/iyi.mod {entry["ModSum"]}\n'
    root=hashlib.sha256(b'\x00'+record.encode()).digest()
    note=f'{name}\n1\n{base64.b64encode(root).decode()}\n'.encode()
    note_file=w/'note'; note_file.write_bytes(note)
    sig=subprocess.check_output(['openssl','pkeyutl','-sign','-rawin','-keyform','DER','-inkey',str(key),'-in',str(note_file)])
    signed=note+b'\n'+('\u2014 '+name+' '+base64.b64encode(kid+sig).decode()+'\n').encode()
    lookup=w/label/'lookup'/f'{path}@{version}'; lookup.parent.mkdir(parents=True,exist_ok=True)
    lookup.write_bytes(b'0\n'+record.encode()+b'\n'+signed)
key.unlink()
PY
key="$(cat "$WORK/verifier")"
printf 'module example.test/user/app\n' > iyi.mod
rm -f iyi.sum
export IYI_PROXY="file://$WORK/proxy" IYI_CACHE_DIR="$WORK/log-good" IYI_SUMDB="$key file://$WORK/good"
"$IYI" get "$module@$version" > "$WORK/log-good.log" 2>&1
echo 'ok: signed sumdb accepted'
printf 'module example.test/user/app\n' > iyi.mod
printf 'example.test/user/other v1.0.0 h2:%064d\n' 0 > iyi.sum
cp iyi.sum "$WORK/before.sum"
export IYI_CACHE_DIR="$WORK/log-bad" IYI_SUMDB="$key file://$WORK/bad"
if "$IYI" get "$module@$version" > "$WORK/log-bad.log" 2>&1; then echo 'FAIL: disagreeing sumdb accepted' >&2; exit 1; fi
cmp "$WORK/before.sum" iyi.sum
python3 - "$WORK/log-bad.log" <<'PY'
import re,sys
s=open(sys.argv[1]).read(); assert len(set(re.findall(r'h2:[0-9a-f]{64}',s)))>=2,s
PY
echo 'ok: disagreeing sumdb refused with both hashes and sum unchanged'
# Removing the sumdb guard makes the same source acceptable.
IYI_CACHE_DIR="$WORK/log-off" IYI_SUMDB=off "$IYI" get "$module@$version" > /dev/null
echo 'ok: sumdb negative control'

# Private modules use git directly and do not contact the checksum database.
if IYI_CACHE_DIR="$WORK/not-private" IYI_PROXY=off IYI_PRIVATE='' IYI_SUMDB=off \
  "$IYI" get "$module@$version" > /dev/null 2>&1; then
  echo 'FAIL: cold off mode bypassed the proxy without IYI_PRIVATE' >&2; exit 1
fi
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
IYI_CACHE_DIR="$WORK/private" IYI_PROXY=off IYI_PRIVATE='example.test/user' IYI_SUMDB="$key file://$WORK/missing" \
  "$IYI" get "$module@$version" > /dev/null
echo 'ok: private module bypasses proxy and sumdb'

# Isolate the PATH from git. Only commands needed by curl and the system
# compiler/linker are visible to the compiler process.
mkdir -p "$WORK/tools"
for cmd in curl cc clang ld as ar xcrun sh dirname uname; do
  found="$(command -v "$cmd" || true)"
  [ -z "$found" ] || ln -s "$found" "$WORK/tools/$cmd"
done
printf 'module example.test/user/app\nrequire %s %s\n' "$module" "$version" > iyi.mod
printf 'import example.test/user/plain::{value}\nputs value\n' > main.iyi
rm -f iyi.sum
PATH="$WORK/tools" IYI_CACHE_DIR="$WORK/no-git" IYI_SUMDB=off IYI_PROXY="file://$WORK/proxy" \
  "$IYI" build main.iyi -o "$WORK/app-bin"
echo 'ok: build from proxy with no git on PATH'
rm -rf "$WORK/no-git/mod/$module@$version"
PATH="$WORK/tools" IYI_CACHE_DIR="$WORK/no-git" IYI_SUMDB=off IYI_PROXY=off \
  "$IYI" build main.iyi -o "$WORK/app-warm"
if PATH="$WORK/tools" IYI_CACHE_DIR="$WORK/off-cold" IYI_SUMDB=off IYI_PROXY=off \
   "$IYI" build main.iyi -o "$WORK/app-cold" > "$WORK/off.log" 2>&1; then echo 'FAIL: off fetched cold module' >&2; exit 1; fi
grep -q 'IYI_PROXY=off' "$WORK/off.log"
printf '\n# local corruption\n' >> "$WORK/no-git/mod/$module@$version/plain.iyi"
if IYI_CACHE_DIR="$WORK/no-git" "$IYI" mod verify > "$WORK/verify.log" 2>&1; then
  echo 'FAIL: mod verify accepted a modified cache' >&2; exit 1
fi
grep -q 'not what it was' "$WORK/verify.log"
echo 'ok: mod verify detects a changed checkout'
echo 'ok: off uses warm cache and refuses a cold cache'

# A curl shim returns a controlled 500 without a network listener.
mkdir -p "$WORK/shim"
real_curl="$(command -v curl)"
cat > "$WORK/shim/curl" <<SH
#!/bin/sh
case "\$*" in *https://failure.invalid/*) printf 500; exit 22;; esac
exec "$real_curl" "\$@"
SH
chmod +x "$WORK/shim/curl"
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
PATH="$WORK/shim:$PATH" IYI_CACHE_DIR="$WORK/fallback-404" IYI_SUMDB=off \
  IYI_PROXY="file://$WORK/absent,file://$WORK/proxy" "$IYI" get "$module@$version" > /dev/null
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
if PATH="$WORK/shim:$PATH" IYI_CACHE_DIR="$WORK/fallback-comma" IYI_SUMDB=off \
  IYI_PROXY="https://failure.invalid,file://$WORK/proxy" "$IYI" get "$module@$version" > /dev/null 2>&1; then
  echo 'FAIL: comma fell through on 500' >&2; exit 1
fi
PATH="$WORK/shim:$PATH" IYI_CACHE_DIR="$WORK/fallback-pipe" IYI_SUMDB=off \
  IYI_PROXY="https://failure.invalid|file://$WORK/proxy" "$IYI" get "$module@$version" > /dev/null
echo 'ok: comma falls through on 404, pipe but not comma on 500'
echo 'offline package proxy checks passed'

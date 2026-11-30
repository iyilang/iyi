#!/usr/bin/env bash
# Offline proxy and checksum-log integration gate. The only signing key below
# is a deterministic test key, never used by staging or production.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$ROOT/.build/iyi}"
WORK="$(mktemp -d)"
SERVER_PID=
cleanup() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || :; wait "$SERVER_PID" 2>/dev/null || :; fi
  rm -rf "$WORK"
}
trap cleanup EXIT
unset http_proxy HTTP_PROXY https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY SSL_CERT_DIR
PY=
for candidate in "$(command -v python3 || :)" /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  [ -x "$candidate" ] || continue
  if "$candidate" -c 'import ssl,sys; sys.exit(not ssl.HAS_TLSv1_3)' 2>/dev/null; then PY="$candidate"; break; fi
done
[ -n "$PY" ] || { echo 'proxy gate: no Python with TLS 1.3 support' >&2; exit 1; }
PYTHON="$PY" bash "$ROOT/bench/fetch_helper/certs.sh" "$WORK" >"$WORK/certs.log" 2>&1 || { cat "$WORK/certs.log" >&2; exit 1; }
"$PY" "$ROOT/bench/fetch_server.py" --certs "$WORK" --root "$WORK/proxy" >"$WORK/ports" 2>"$WORK/server.err" &
SERVER_PID=$!
for i in $(seq 1 100); do [ -s "$WORK/ports" ] && break; kill -0 "$SERVER_PID" 2>/dev/null || break; sleep .1; done
[ -s "$WORK/ports" ] || { echo 'proxy gate: fixture server failed to start' >&2; cat "$WORK/server.err" >&2; exit 1; }
port() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$WORK/ports" "$1"; }
GOOD="https://127.0.0.1:$(port good)"
WRONG="https://127.0.0.1:$(port wrong_host)"
export SSL_CERT_FILE="$WORK/root.pem"
hits() {
  "$PY" -c 'import http.client,ssl,sys; c=http.client.HTTPSConnection("127.0.0.1",int(sys.argv[1]),context=ssl.create_default_context(cafile=sys.argv[2])); c.request("GET","/hits"); print(c.getresponse().read().decode())' "$(port good)" "$SSL_CERT_FILE"
}
before_hits="$(hits)"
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
fixture Upper example.test/user/Upper v1.2.3
sha="$(git -C "$WORK/work/pseudo" rev-parse HEAD)"
stamp="$(git -C "$WORK/work/pseudo" show -s --format=%ct "$sha" | python3 -c 'import datetime,sys;print(datetime.datetime.fromtimestamp(int(sys.stdin.read()),datetime.timezone.utc).strftime("%Y%m%d%H%M%S"))')"
pseudo="v0.0.0-${stamp}-${sha:0:12}"

for item in "plain@v1.2.3" "crlf@v1.2.3" "link@v1.2.3" "major/v2@v2.0.0" "pseudo@$pseudo" "Upper@v1.2.3"; do
  module="example.test/user/${item%@*}"; version="${item#*@}"
  escaped="$(printf '%s' "$module" | python3 -c 'import sys; print("".join("!"+c.lower() if "A"<=c<="Z" else c for c in sys.stdin.read()))')"
  export IYI_CACHE_DIR="$WORK/direct" IYI_PROXY=direct
  rm -f iyi.sum
  "$IYI" mod download -json "$module@$version" > "$WORK/direct.json"
  if [ "$item" = "plain@v1.2.3" ]; then cp "$WORK/direct.json" "$WORK/plain.json"; fi
  src="$WORK/direct/mod/cache/download/$escaped/@v"
  mkdir -p "$WORK/proxy/$escaped/@v"
  cp "$src/$version.info" "$src/$version.mod" "$src/$version.zip" "$WORK/proxy/$escaped/@v/"
  if [ "${item%@*}" != pseudo ]; then
    printf '%s\n' "$version" > "$WORK/proxy/$escaped/@v/list"
    cp "$src/$version.info" "$WORK/proxy/$escaped/@latest"
  fi
  cp iyi.sum "$WORK/expected.sum"
  rm -f iyi.sum
  export IYI_CACHE_DIR="$WORK/proxy-cache" IYI_PROXY="$GOOD/files"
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
# Shared cache: the refused tree and zip are not left where a project with
# no iyi.sum line and default settings reads them; that project fetches
# its own copy and records the untampered hash.
test ! -e "$WORK/tampered/mod/$module@$version"
test ! -e "$WORK/tampered/mod/cache/download/$module/@v/$version.zip"
mkdir -p "$WORK/fresh"
printf 'module example.test/user/fresh\n' > "$WORK/fresh/iyi.mod"
(cd "$WORK/fresh" && env -u IYI_PROXY IYI_CACHE_DIR="$WORK/tampered" IYI_SUMDB=off "$IYI" get "$module@$version" > /dev/null)
grep -qxF "$(grep -F "$module $version h2:" "$WORK/locked.sum")" "$WORK/fresh/iyi.sum"
echo 'ok: a refused proxy tree is not left in a shared cache'
rm -f iyi.sum
IYI_CACHE_DIR="$WORK/tampered-no-lock" IYI_SUMDB=off "$IYI" get "$module@$version" > /dev/null
echo 'ok: without a prior hash, the modified tree is accepted'
mv "$WORK/original.zip" "$WORK/proxy/$module/@v/$version.zip"
echo 'ok: tampered archive refused with both hashes'

# The manifest used for resolution must match the archive's manifest.
cp "$WORK/proxy/$module/@v/$version.zip" "$WORK/safe.zip"
python3 - "$WORK/proxy/$module/@v/$version.zip" <<'PY'
import sys,zipfile
p=sys.argv[1]
with zipfile.ZipFile(p) as z: files={n:z.read(n) for n in z.namelist()}
name=next(n for n in files if n.endswith('/iyi.mod'))
files[name]+=b'# a different manifest\n'
with zipfile.ZipFile(p,'w',compression=zipfile.ZIP_STORED) as z:
    for n,b in files.items(): z.writestr(n,b)
PY
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
if IYI_CACHE_DIR="$WORK/mod-mismatch" IYI_SUMDB=off "$IYI" get "$module@$version" > "$WORK/mod-mismatch.log" 2>&1; then
  echo 'FAIL: archive manifest disagreed with resolution manifest' >&2; exit 1
fi
test ! -e iyi.sum
grep -q 'manifest hashes to' "$WORK/mod-mismatch.log"
mv "$WORK/safe.zip" "$WORK/proxy/$module/@v/$version.zip"
echo 'ok: archive and resolution manifests must agree'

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

# Make a single-record transparency log with a deterministic RFC 8032 test
# key. This small independent signer needs only Python's standard library.
python3 - "$WORK" <<'PY'
import base64, hashlib, json, pathlib, sys
q=2**255-19
order=2**252+27742317777372353535851937790883648493
inv=lambda n: pow(n,q-2,q)
d=(-121665*inv(121666))%q
y=4*inv(5)%q
x2=(y*y-1)*inv(d*y*y+1)%q
x=pow(x2,(q+3)//8,q)
if (x*x-x2)%q: x=x*pow(2,(q-1)//4,q)%q
if x&1: x=q-x
base=(x,y)
def add(p,r):
    x,y=p; u,v=r; k=d*x*u*y*v%q
    return ((x*v+y*u)*inv(1+k)%q, (y*v+x*u)*inv(1-k)%q)
def mul(n,p):
    result=(0,1)
    while n:
        if n&1: result=add(result,p)
        p=add(p,p); n//=2
    return result
def encode(p):
    x,y=p
    return (y|((x&1)<<255)).to_bytes(32,'little')
digest=hashlib.sha512(bytes(range(32))).digest()
scalar=int.from_bytes(digest[:32],'little')
scalar=(scalar&((1<<254)-8))|(1<<254)
pub=encode(mul(scalar,base))
def sign(message):
    r=int.from_bytes(hashlib.sha512(digest[32:]+message).digest(),'little')%order
    encoded_r=encode(mul(r,base))
    k=int.from_bytes(hashlib.sha512(encoded_r+pub+message).digest(),'little')%order
    return encoded_r+((r+k*scalar)%order).to_bytes(32,'little')
w=pathlib.Path(sys.argv[1]); entry=json.loads((w/'plain.json').read_text())
name='sum.test'; path=entry['Path']; version=entry['Version']
encoded=b'\x01'+pub
kid=hashlib.sha256(name.encode()+b'\n'+encoded).digest()[:4]
verifier=name+'+'+kid.hex()+'+'+base64.b64encode(encoded).decode()
(w/'verifier').write_text(verifier)
for label, wrong in [('good',False),('bad',True)]:
    tree=entry['Sum'] if not wrong else 'h2:'+('0'*64)
    record=f'{path} {version} {tree}\n{path} {version}/iyi.mod {entry["ModSum"]}\n'
    root=hashlib.sha256(b'\x00'+record.encode()).digest()
    note=f'{name}\n1\n{base64.b64encode(root).decode()}\n'.encode()
    sig=sign(note)
    signed=note+b'\n'+('\u2014 '+name+' '+base64.b64encode(kid+sig).decode()+'\n').encode()
    lookup=w/label/'lookup'/f'{path}@{version}'; lookup.parent.mkdir(parents=True,exist_ok=True)
    lookup.write_bytes(b'0\n'+record.encode()+b'\n'+signed)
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
echo 'ok: private module bypasses proxy and sumdb, even under IYI_PROXY=off, as in Go'

# Only the system compiler and linker tools are visible to the compiler.
mkdir -p "$WORK/tools"
for cmd in cc clang ld as ar xcrun sh dirname uname; do
  found="$(command -v "$cmd" || true)"
  [ -z "$found" ] || ln -s "$found" "$WORK/tools/$cmd"
done
printf 'module example.test/user/app\nrequire %s %s\n' "$module" "$version" > iyi.mod
printf 'import example.test/user/plain::{value}\nputs value\n' > main.iyi
rm -f iyi.sum
PATH="$WORK/tools" IYI_CACHE_DIR="$WORK/no-git" IYI_SUMDB=off IYI_PROXY="$GOOD/files" \
  "$IYI" build main.iyi -o "$WORK/app-bin"
echo 'ok: HTTPS build from proxy with no git or curl on PATH'
rm -rf "$WORK/no-git/mod/$module@$version"
PATH="$WORK/tools" IYI_CACHE_DIR="$WORK/no-git" IYI_SUMDB=off IYI_PROXY=off \
  "$IYI" build main.iyi -o "$WORK/app-warm"
if PATH="$WORK/tools" IYI_CACHE_DIR="$WORK/off-cold" IYI_SUMDB=off IYI_PROXY=off \
   "$IYI" build main.iyi -o "$WORK/app-cold" > "$WORK/off.log" 2>&1; then echo 'FAIL: off fetched cold module' >&2; exit 1; fi
grep -q 'IYI_PROXY=off' "$WORK/off.log"
IYI_CACHE_DIR="$WORK/no-git" "$IYI" mod verify > /dev/null
cachezip="$WORK/no-git/mod/cache/download/$module/@v/$version.zip"
cp "$cachezip" "$WORK/cached-good.zip"
python3 - "$cachezip" <<'PY'
import sys,zipfile
p=sys.argv[1]
with zipfile.ZipFile(p) as z: files={n:z.read(n) for n in z.namelist()}
name=next(n for n in files if n.endswith('/plain.iyi'))
files[name]+=b'\n# changed cached archive\n'
with zipfile.ZipFile(p,'w',compression=zipfile.ZIP_STORED) as z:
    for n,b in files.items(): z.writestr(n,b)
PY
if IYI_CACHE_DIR="$WORK/no-git" "$IYI" mod verify > "$WORK/verify-zip.log" 2>&1; then
  echo 'FAIL: mod verify accepted a modified cached archive' >&2; exit 1
fi
grep -q 'not what it was' "$WORK/verify-zip.log"
mv "$WORK/cached-good.zip" "$cachezip"
echo 'ok: mod verify detects a changed cached archive'
printf '\n# local corruption\n' >> "$WORK/no-git/mod/$module@$version/plain.iyi"
if IYI_CACHE_DIR="$WORK/no-git" "$IYI" mod verify > "$WORK/verify.log" 2>&1; then
  echo 'FAIL: mod verify accepted a modified cache' >&2; exit 1
fi
grep -q 'not what it was' "$WORK/verify.log"
echo 'ok: mod verify detects a changed checkout'
echo 'ok: off uses warm cache and refuses a cold cache'

# Real status responses and a TLS failure exercise the separator policy.
for code in 404 410; do
  printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
  IYI_CACHE_DIR="$WORK/fallback-$code" IYI_SUMDB=off \
    IYI_PROXY="$GOOD/fail/$code,$GOOD/files" "$IYI" get "$module@$version" > /dev/null
done
for failure in "$GOOD/fail/500" "$WRONG/files"; do
  printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
  if IYI_CACHE_DIR="$WORK/fallback-comma" IYI_SUMDB=off \
    IYI_PROXY="$failure,$GOOD/files" "$IYI" get "$module@$version" > /dev/null 2>&1; then
    echo 'FAIL: comma fell through on server or TLS failure' >&2; exit 1
  fi
  IYI_CACHE_DIR="$WORK/fallback-pipe" IYI_SUMDB=off \
    IYI_PROXY="$failure|$GOOD/files" "$IYI" get "$module@$version" > /dev/null
  rm -rf "$WORK/fallback-comma" "$WORK/fallback-pipe"
done
after_hits="$(hits)"
[ "$after_hits" -gt "$((before_hits + 1))" ] || { echo 'FAIL: HTTPS fixture received no requests' >&2; exit 1; }
echo 'ok: HTTPS comma falls through on 404 and 410; pipe falls through on 500 and TLS failure'
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
IYI_CACHE_DIR="$WORK/latest" IYI_SUMDB=off IYI_PROXY="file://$WORK/proxy" "$IYI" get "$module" > /dev/null
mv "$WORK/proxy/$module/@v/list" "$WORK/saved-list"
printf 'module example.test/user/app\n' > iyi.mod; rm -f iyi.sum
IYI_CACHE_DIR="$WORK/on-demand" IYI_SUMDB=off IYI_PROXY="file://$WORK/proxy" "$IYI" get "$module@$version" > /dev/null
mv "$WORK/saved-list" "$WORK/proxy/$module/@v/list"
echo 'ok: latest and exact versions do not require a fresh list'
echo 'offline package proxy checks passed'

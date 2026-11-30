#!/usr/bin/env bash
# Mutation proofs for the module proxy client's security guards.
#
# bench/packages_proxy_guards.cr asks each guard directly: path traversal,
# the path@version/ prefix, symlink modes and the count, depth and name
# limits in a module zip; the iyi.sum hash comparisons; the checksum-database
# calls, including an s1: line restated as h2:; a fetched tree, zip or
# manifest staying out of the cache until its check passes; private modules
# reaching neither the proxy nor the checksum database; fallback on 404 and
# 410 only; IYI_PROXY=off running no network tool; curl ignoring ~/.curlrc;
# and case-escaped cache paths. It runs once against the real
# sources, where every check must hold, then once per mutation below, each
# of which deletes one guard; the check that names the guard must then fail.
# Network tools are shims that log, so nothing here leaves the machine.
#
#   bash bench/packages_proxy_mutations.sh
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/mutation.sh"
CRYSTAL="${CRYSTAL:-$REPO/bin/crystal}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

build() {
  "$CRYSTAL" build --no-debug "$REPO/bench/packages_proxy_guards.cr" -o "$WORK/guards" > "$WORK/build.log" 2>&1
}

guards() {
  rm -rf "$WORK/run"
  mkdir -p "$WORK/run"
  "$WORK/guards" "$WORK/run" "$@"
}

# 1 only when the named guard is reported as not holding; a build failure
# or a harness error is 2, which prove_mutation counts as no proof.
caught() {
  local name="$1" status=0
  if ! build; then
    sed 's/^/      /' "$WORK/build.log" | tail -20
    return 2
  fi
  guards "$name" > "$WORK/run.log" 2>&1 || status=$?
  sed 's/^/      /' "$WORK/run.log"
  case "$status" in
    1) return 1 ;;
    0) return 0 ;;
    *) return 2 ;;
  esac
}

echo "== 1. every guard holds on the real sources"
build || { cat "$WORK/build.log"; exit 1; }
guards

echo "== 2. mutation proofs: each deleted guard is caught"
ZIP="$REPO/src/compiler/iyi/mod/zip.cr"
SUM="$REPO/src/compiler/iyi/mod/sum.cr"
PROXY="$REPO/src/compiler/iyi/mod/proxy.cr"
TRANSPORT="$REPO/src/compiler/iyi/mod/sumdb/transport.cr"
FETCHER="$REPO/src/compiler/iyi/mod/fetcher.cr"

prove_mutation "zip: a .. segment is accepted" "$ZIP" \
  'part == "." || part == ".."' 'part == "."' -- caught zip-traversal
prove_mutation "zip: an entry outside path@version/ is accepted" "$ZIP" \
  'name.valid_encoding? && name.starts_with?(prefix)' 'name.valid_encoding?' -- caught zip-prefix
prove_mutation "zip: a symlink mode in the central directory is accepted" "$ZIP" \
  '(mode >> 16 & 0o170000).in?(0, 0o100000)' 'true' -- caught zip-format
prove_mutation "iyi.sum: a changed tree hash is accepted" "$SUM" \
  'return if expected == actual' 'return if true' -- caught tree-hash-compare
prove_mutation "iyi.sum: a changed manifest hash is accepted" "$SUM" \
  'raise Sum.changed(key, @sum_path, expected, actual) unless expected == actual' 'nil' -- caught manifest-hash-compare
prove_mutation "sumdb: a new tree hash is not looked up" "$SUM" \
  'SumDB::Transport.verify(selection.path, "v#{selection.version}", actual, false)' 'nil' -- caught sumdb-tree-call
prove_mutation "sumdb: a new manifest hash is not looked up" "$SUM" \
  'SumDB::Transport.verify(selection.path, "v#{selection.version}", actual, true)' 'nil' -- caught sumdb-manifest-call
prove_mutation "sumdb: an s1: line is restated as h2: without a lookup" "$SUM" \
  'SumDB::Transport.verify(selection.path, "v#{selection.version}", actual, manifest: false)' 'nil' -- caught legacy-restate-sumdb
prove_mutation "cache: a fetched tree enters the cache before its check" "$FETCHER" \
  'yield staging' 'settle(staging, target); yield target' -- caught staged-verification
prove_mutation "cache: a proxy manifest is stored before its check" "$FETCHER" \
  'text = String.new(bytes)' 'text = String.new(bytes); store_download(cached, bytes)' -- caught staged-verification
prove_mutation "private: a private module is asked of the proxy" "$PROXY" \
  'return nil if private?(path, "IYI_NOPROXY")' 'return nil if false' -- caught private-no-proxy-request
prove_mutation "private: a private module is asked of the checksum database" "$TRANSPORT" \
  'return if Proxy.private?(path, "IYI_NOSUMDB")' 'return if false' -- caught private-no-sumdb-request
prove_mutation "private: a trailing / makes a pattern match nothing" "$PROXY" \
  "pattern = pattern.rchop('/')" 'pattern = pattern.itself' -- caught private-trailing-slash
prove_mutation "private: an empty IYI_NOPROXY makes every module public" "$PROXY" \
  'ENV[variable]?.presence' 'ENV[variable]?' -- caught private-empty-noproxy
prove_mutation "fallback: a comma falls through on any status" "$PROXY" \
  '(source.fallback_any || ex.missing?)' '(source.fallback_any || true)' -- caught fallback-status
prove_mutation "fallback: every 4xx counts as missing" "$PROXY" \
  '@status == 404 || @status == 410' '@status >= 400' -- caught fallback-status
prove_mutation "off: a cold module falls through to git" "$PROXY" \
  'raise ModError.new("IYI_PROXY=off: #{path} is not in the module cache")' 'return nil' -- caught off-no-network
prove_mutation "cache: two paths differing in case share a checkout" "$FETCHER" \
  '"#{Proxy.escape(path)}@v#{version}"' '"#{path}@v#{version}"' -- caught case-escape
prove_mutation "curl: ~/.curlrc is read" "$PROXY" \
  '"-q", "--fail"' '"--fail"' -- caught curl-arguments
prove_mutation "zip: the entry count is only checked at the end record" "$ZIP" \
  'raise ModError.new("zip: too many files") if entries.size >= MAX_FILES' 'nil' -- caught zip-limits
prove_mutation "zip: any depth is accepted" "$ZIP" \
  'if parts.size > MAX_DEPTH' 'if false' -- caught zip-limits
prove_mutation "zip: names Windows cannot hold are accepted" "$ZIP" \
  'if parts.any? { |part| windows_unsafe?(part) }' 'if false' -- caught zip-limits
echo "packages proxy guard mutations passed"

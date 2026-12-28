#!/bin/sh
# Fetches the iyi that builds this one, and prints the path of its compiler:
#
#   sh scripts/seed.sh [DIRECTORY]      default: .build/seed
#
# seed.lock names the release and the SHA-256 of its archives. An archive that
# is not the one named there is not unpacked. A seed that is there already is
# fetched once: its directory is named after the archive's checksum.
#
# IYI_SEED_ARCHIVE  the archive as a file on this machine, for a build without a
#                   network; it is checked like a fetched one
#
# Needs curl, tar (on Windows unzip or the tar.exe Windows has) and sha256sum or
# shasum.
set -eu

die() { printf 'seed.sh: %s\n' "$*" >&2; exit 1; }

root=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
into=${1:-$root/.build/seed}
version=$(awk '$1 == "version" { print $2 }' "$root/seed.lock")

exe=
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) asset=iyi-$version-linux-x86_64.tar.gz ;;
  Linux-aarch64) asset=iyi-$version-linux-arm64.tar.gz ;;
  Darwin-arm64) asset=iyi-$version-darwin-arm64.tar.gz ;;
  MINGW*-x86_64 | MSYS*-x86_64 | CYGWIN*-x86_64) asset=iyi-$version-windows-x86_64.zip exe=.exe ;;
  *) asset= ;;
esac
expected=$(awk -v name="$asset" '$2 == name { print $1 }' "$root/seed.lock")
[ -n "$expected" ] || die "iyi $version was released for $(awk -v head="iyi-$version-" 'index($2, head) == 1 { sub(/\.(tar\.gz|zip)$/, "", $2); printf "%s%s", comma, substr($2, length(head) + 1); comma = ", " }' "$root/seed.lock"), and this is $(uname -s) $(uname -m): name an iyi that runs here as \`make seed=PATH\` (\`make iyi_for target=TRIPLE\` makes one where iyi runs already)"

there=$into/$(printf %.16s "$expected")
if [ ! -x "$there/bin/iyi$exe" ]; then
  mkdir -p "$into"
  tmp=$(mktemp -d "$into/fetch.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  if [ -n "${IYI_SEED_ARCHIVE:-}" ]; then
    cp "$IYI_SEED_ARCHIVE" "$tmp/$asset" || die "cannot read $IYI_SEED_ARCHIVE"
  else
    url=https://github.com/iyilang/iyi/releases/download/v$version/$asset
    printf 'fetching iyi %s, which builds this one: %s\n' "$version" "$url" >&2
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 3 -o "$tmp/$asset" "$url" || die "cannot fetch $url"
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$tmp/$asset")
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$tmp/$asset")
  else
    die "neither sha256sum nor shasum is here to check $asset"
  fi
  actual=$(printf %s "$actual" | tr -d '\\' | awk '{ print $1 }')
  [ "$actual" = "$expected" ] || die "$asset is not the archive seed.lock names: expected $expected, got $actual. Nothing was unpacked"
  mkdir "$tmp/iyi"
  case "$asset" in
    *.zip)
      if command -v unzip >/dev/null 2>&1; then
        unzip -q "$tmp/$asset" -d "$tmp/iyi" || die "cannot unpack $asset"
      else
        # Git's shell may come without unzip, and its tar reads no zip. Windows' own does.
        "$(cygpath -u "${SYSTEMROOT:-C:/Windows}")/System32/tar.exe" -xf "$(cygpath -m "$tmp/$asset")" -C "$(cygpath -m "$tmp/iyi")" || die "cannot unpack $asset"
      fi
      ;;
    *) tar -xzof "$tmp/$asset" -C "$tmp/iyi" || die "cannot unpack $asset" ;;
  esac
  # Another build of this checkout may have been first.
  mv "$tmp/iyi" "$there" 2>/dev/null || [ -x "$there/bin/iyi$exe" ] || die "cannot write $there"
fi
printf '%s\n' "$there/bin/iyi$exe"

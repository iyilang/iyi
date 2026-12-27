#!/usr/bin/env bash
# Installing over an install leaves nothing of the old one behind.
#
# `install.sh` unpacks a tarball into a prefix. `tar` writes the files it
# carries and knows nothing about the ones the release deleted, so an
# upgrade used to leave them lying in the prefix - and `share/iyi/src` is a
# library, not a pile of files: a module a release removed is still found by
# the import that names it. On a machine that had upgraded in place, one file
# of an older release broke every build against the library it was in.
#
# The fresh-install gate beside this one could never see it: it installs into
# an empty directory, which is the path only a first-time user takes. This one
# installs, plants a module no release has, installs again, and asks for two
# things: the planted file is gone, and no program finds it any more.
#
#   bash bench/install_upgrade.sh <directory holding the tarball>
#
# The directory is what the release job writes and what CI's clean room
# already has: one `iyi-<version>-<target>.tar.gz` and a `SHA256SUMS`
# beside it.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
dist="${1:-$here/.build}"

shopt -s nullglob
tarballs=("$dist"/iyi-*.tar.gz)
shopt -u nullglob
if [ ${#tarballs[@]} -eq 0 ]; then
  echo "install upgrade: no iyi-*.tar.gz in $dist, so this checked nothing"
  exit 1
fi
# A release directory holds one; a build directory holds every tarball
# ever built there, and the one this run means is the newest.
newest="${tarballs[0]}"
for candidate in "${tarballs[@]}"; do
  if [ "$candidate" -nt "$newest" ]; then
    newest="$candidate"
  fi
done
tarball="$(basename "$newest")"
version="${tarball#iyi-}"
version="${version%-*-*.tar.gz}"
echo "install upgrade: $tarball"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
prefix="$work/prefix"

# The installer verifies what it downloads, so it needs a SHA256SUMS. A
# release directory arrives with one; a build directory does not, and the
# line this run needs is the one for the tarball above - checksumming
# every tarball a build directory has ever held is half a gigabyte of
# reading for one line. The file is written beside the archive, where the
# installer looks.
# Computed here rather than copied from the release directory: the step
# before this one in CI corrupts that file on purpose, to prove the
# installer refuses a tarball that does not match it. This gate is about
# what an upgrade leaves behind, so it gives the installer a checksum
# that is true of the archive it is about to unpack.
cp "$newest" "$work/$tarball"
if command -v sha256sum > /dev/null 2>&1; then
  (cd "$work" && sha256sum "$tarball") > "$work/SHA256SUMS"
elif command -v shasum > /dev/null 2>&1; then
  (cd "$work" && shasum -a 256 "$tarball") > "$work/SHA256SUMS"
else
  echo "install upgrade: neither sha256sum nor shasum is here, and the installer verifies"
  exit 1
fi

export IYI_RELEASE_URL="file://$work"
export IYI_VERSION="$version"

failures=0
step() {
  if [ "$2" = "ok" ]; then
    printf 'install upgrade ok   %s  %s\n' "$1" "${3:-}"
  else
    printf 'install upgrade FAIL %s  %s\n' "$1" "${3:-}"
    failures=$((failures + 1))
  fi
}

# Python lists what Apple's tar keeps to itself: the `._f` it writes for the extended attributes of `f`, which another
# tar unpacks as files, sources of the library among them.
if extra="$(python3 -c 'import sys, tarfile
print(sum(name.rsplit("/", 1)[-1].startswith("._") for name in tarfile.open(sys.argv[1]).getnames()))' "$newest")" && [ "$extra" = 0 ]; then
  step "the archive holds no file of Apple's attributes" "ok"
else
  step "the archive holds no file of Apple's attributes" "FAIL" "$extra of them"
fi

# A program that imports the stale module, to prove the bite rather than only
# the tidiness.
cat > "$work/stale.iyi" <<'PROG'
module stale

import std/gone_in_the_next_release::{left_behind}

puts left_behind
PROG

stale_path="share/iyi/src/std/gone_in_the_next_release.iyi"

# A module an older release shipped and this one does not.
plant() {
  mkdir -p "$(dirname "$prefix/$stale_path")"
  printf 'module std/gone_in_the_next_release\n\npub def left_behind : String\n  "left behind"\nend\n' > "$prefix/$stale_path"
}

finds_stale() {
  env -u IYI_PATH -u CRYSTAL_PATH "$prefix/bin/iyi" check "$work/stale.iyi" > "$1" 2>&1
}

install_again() {
  IYI_PREFIX="$prefix" sh "$here/install.sh" > "$1" 2>&1 ||
    { cat "$1"; echo "install upgrade: an install failed"; exit 1; }
}

# ── The upgrade every machine that has iyi today will take ─────────────
#
# An install from before this script wrote down what it owns. There is no
# list to remove, so the library directory - which iyi owns whole - is
# replaced.
# An old daemon beside the new compiler would serve its builds: it is the archive's own afterwards, or gone.
daemon_settled() {
  local said="$1" want
  if want="$(tar -xzOf "$work/$tarball" ./bin/iyi-daemon 2>/dev/null | cksum)"; then
    if [ "$(cksum < "$prefix/bin/iyi-daemon")" = "$want" ]; then step "$said" "ok" "the archive's own is there"
    else step "$said" "FAIL" "it is not the archive's"; fi
  elif [ -e "$prefix/bin/iyi-daemon" ]; then
    step "$said" "FAIL" "the old one is still there"
  else
    step "$said" "ok" "the old one is gone"
  fi
}

install_again "$work/first.log"
rm -f "$prefix/share/iyi/installed-files"
plant
echo old > "$prefix/bin/iyi-daemon"

if finds_stale "$work/poisoned.log"; then
  step "a stale library file is found by an import" "ok"
else
  step "a stale library file is found by an import" "FAIL" \
       "it is not, so this gate is no longer watching what it says: $(grep -o 'Error.*' "$work/poisoned.log" | head -n 1 | cut -c1-100)"
fi

install_again "$work/second.log"
if [ -e "$prefix/$stale_path" ]; then
  step "an install with no file list is replaced, not merged into" "FAIL" \
       "the planted file is still there"
else
  step "an install with no file list is replaced, not merged into" "ok" \
       "the planted file is gone"
fi

if ! finds_stale "$work/after.log" && grep -q "gone_in_the_next_release" "$work/after.log"; then
  step "and no import finds it" "ok" \
       "$(grep -o 'Error.*' "$work/after.log" | head -n 1 | cut -c1-60)"
else
  step "and no import finds it" "FAIL" \
       "$(tail -n 3 "$work/after.log" | tr '\n' ' ' | cut -c1-140)"
fi

daemon_settled "a daemon of an install with no file list does not stay"

# ── And the upgrade from an install this script wrote ──────────────────
#
# Here the file *is* one the previous release shipped, so it is in the
# list that install wrote, and removing exactly the list is what takes it
# away. Adding the path by hand is not cheating: it is what the older
# install's own `tar -tzf` would have recorded.
plant
echo old > "$prefix/bin/iyi-daemon"
gone_dir=share/iyi/gone_in_the_next_release
mkdir -p "$prefix/$gone_dir"
ln -s .. "$prefix/$gone_dir/link"
printf '%s\n' "$stale_path" bin/iyi-daemon "$gone_dir/" "$gone_dir/link" >> "$prefix/share/iyi/installed-files"
install_again "$work/third.log"

if [ -e "$prefix/$stale_path" ]; then
  step "a file the last release shipped and this one does not is removed" \
       "FAIL" "the planted file is still there"
else
  step "a file the last release shipped and this one does not is removed" \
       "ok" "removed by the list the last install wrote"
fi

daemon_settled "nor one the last release shipped"

if [ -e "$prefix/$gone_dir" ]; then
  step "nor a directory that held a link to a directory" "FAIL" "$gone_dir is still there"
else
  step "nor a directory that held a link to a directory" "ok" "gone with its link"
fi

# What the list must *not* do: reach outside the prefix or take a file no
# install of iyi's ever wrote.
mine="$prefix/share/iyi/my-notes.txt"
echo "a person's own file, under the install" > "$mine"
outside="$work/not-iyi.txt"
echo "not iyi's" > "$outside"
printf '../not-iyi.txt\n/etc/passwd\n' >> "$prefix/share/iyi/installed-files"
install_again "$work/fourth.log"
if [ -f "$outside" ]; then
  step "a list that climbs out of the prefix is refused" "ok" \
       "the file beside the prefix is untouched"
else
  step "a list that climbs out of the prefix is refused" "FAIL" \
       "$outside was removed"
fi

# The upgrade has to leave a working install, not just a clean one.
if env -u IYI_PATH -u CRYSTAL_PATH "$prefix/bin/iyi" run \
     "$prefix/share/iyi/samples/hello.iyi" > "$work/hello.log" 2>&1; then
  step "and an iyi program still runs" "ok" \
       "$(head -n 1 "$work/hello.log" | cut -c1-40)"
else
  step "and an iyi program still runs" "FAIL" \
       "$(tail -n 2 "$work/hello.log" | tr '\n' ' ' | cut -c1-120)"
fi

# A manifest is what makes the removal exact rather than a directory
# wipe: the prefix is shared with whatever else lives under it.
owned=0
if [ -f "$prefix/share/iyi/installed-files" ]; then
  owned="$(grep -c . "$prefix/share/iyi/installed-files" | tr -d ' ')"
fi
# The binary is the one path every install of iyi has, so a list without
# it is a list nothing wrote - which is how this step tells "the
# installer recorded what it unpacked" from "a file happens to be here".
if [ "$owned" -gt 100 ] && grep -qx 'bin/iyi' "$prefix/share/iyi/installed-files"; then
  step "the install says what it owns" "ok" "$owned paths, bin/iyi among them"
else
  step "the install says what it owns" "FAIL" \
       "$owned path(s), and bin/iyi is $(grep -qx 'bin/iyi' "$prefix/share/iyi/installed-files" 2>/dev/null && echo in || echo "not in") the list"
fi

if [ "$failures" -gt 0 ]; then
  echo "install upgrade: $failures step(s) failed"
  exit 1
fi
echo "install upgrade: an install over an install is the install, not both"

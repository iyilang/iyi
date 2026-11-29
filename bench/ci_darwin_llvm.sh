#!/usr/bin/env bash
# Where a darwin CI job finds the static LLVM (scripts/build-static-llvm.sh),
# written to $GITHUB_ENV as LLVM_STATIC. One script for the eight darwin jobs,
# because a step copied into each is eight steps the day one is edited.
#
# On GitHub's runner, a fresh VM per job, the job restores `~/llvm-static`
# from the cache before this step and LLVM_CACHE_HIT says whether it did: on a
# miss it is built here, 25 to 37 minutes on macos-15 (run 41131916587). An
# entry that does not run on this image - one another provider's image saved
# under the same key - is built again and says so, because a job that
# rebuilt it in silence would do so on every run.
#
# On the project's Mac runners (self-hosted) it is built once per recipe hash,
# SDK and deployment target and kept on the machine, in a directory those
# name: never the machine's own `~/llvm-static`. Runners on one machine share
# a home directory, so one job builds it while the others wait on the lock,
# and a run with another recipe gets a directory of its own instead of
# deleting the one a running job links against. A `.stamp` is written last,
# so a build cut short is built again.
#
# Needs MACOSX_DEPLOYMENT_TARGET and LLVM_RECIPE_HASH, the workflow's
# `hashFiles` of the recipe. RUNNER_ENVIRONMENT is the runner's own.
set -euo pipefail

: "${MACOSX_DEPLOYMENT_TARGET:?}" "${LLVM_RECIPE_HASH:?}" "${GITHUB_ENV:?}"
recipe="$(cd "$(dirname "$0")/.." && pwd)/scripts/build-static-llvm.sh"

if [ "${RUNNER_ENVIRONMENT:-github-hosted}" = self-hosted ]; then
  stamp="sdk$(xcrun --show-sdk-version)-$(xcodebuild -version | awk '/Build version/ {print $3}')-$MACOSX_DEPLOYMENT_TARGET-$LLVM_RECIPE_HASH"
  dir="$HOME/iyi-ci/llvm-static-$stamp"
  mkdir -p "$HOME/iyi-ci"
  lockf -k "$HOME/iyi-ci/llvm-static.lock" bash -ec '
    [ -f "$1/.stamp" ] && exit 0
    rm -rf "$1"
    bash "$3" "$1"
    echo "$2" > "$1/.stamp"' _ "$dir" "$stamp" "$recipe"
else
  dir="$HOME/llvm-static"
  if [ "${LLVM_CACHE_HIT:-}" != true ]; then
    bash "$recipe" "$dir"
  elif ! "$dir/bin/llvm-config" --version > /dev/null 2>&1; then
    echo "::warning::the cached static LLVM does not run on this image, so it is built here and every run pays for it: change the cache key"
    rm -rf "$dir"
    bash "$recipe" "$dir"
  fi
fi

echo "static LLVM $("$dir/bin/llvm-config" --version) in $dir"
echo "LLVM_STATIC=$dir" >> "$GITHUB_ENV"

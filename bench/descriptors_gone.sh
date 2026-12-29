#!/usr/bin/env bash
# Drives bench/descriptors_gone.iyi: a pool that grows in a process with no
# file descriptor left.
#
#     bash bench/descriptors_gone.sh
#
# The program takes every descriptor the limit leaves it, then spawns 200
# tasks ten times on a pool of eight that has started one worker.
#
#   1. The program, plain and --release, under `ulimit -n 64`: every task
#      answers on the worker the pool has.
#   2. Failure proof: a runtime whose new worker makes its own poller, as it
#      did; the first one started out of descriptors panics.
#   3. On Linux, a first collection that finds no descriptor left for
#      /proc/self/maps: a list only the main thread's stack holds is whole
#      after it. Failure proof: a runtime that gives up there, as it did.
#
# Linux and macOS: Windows has one port for the process and no such limit.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
export IYI_WORKERS=8

fail() {
  echo "FAIL: $1"
  [ -z "${2:-}" ] || head -30 "$2"
  exit 1
}

# build <name> <program> [flag]: with the runtime under ./src-<name> if there is one.
build() {
  local path="$REPO/src"
  [ ! -d "src-$1" ] || path="$WORK/src-$1:$REPO/src"
  IYI_PATH="$path" "$IYI" build ${3:+"$3"} "$2" -o "$1" > "build-$1.log" 2>&1 ||
    fail "$1 did not build" "build-$1.log"
}

# run <name>: its exit status in `code`, what it wrote in <name>.txt.
run() {
  (
    ulimit -n 64 || exit 76
    exec timeout -k 5 120 "./$1"
  ) > "$1.txt" 2>&1
  code=$?
  [ "$code" -ne 76 ] || fail "this shell sets no limit of 64 descriptors" "$1.txt"
}

# holds <name>: 2001, how many descriptors it took (fewer than the limit), then 420100 ten times.
holds() {
  [ "$code" -eq 0 ] && awk '
    NR == 1 { ok = $0 == "2001"; next }
    NR == 2 { ok = ok && $0 ~ /^[0-9]+$/ && $0 > 0 && $0 < 64; next }
    { ok = ok && $0 == "420100" }
    END { exit !(ok && NR == 12) }' "$1.txt"
}

# caught <name> <message>: the copy ended with *message*.
caught() {
  run "$1"
  { [ "$code" -ne 0 ] && [ "$code" -ne 124 ] && [ "$code" -ne 137 ] && grep -Fq "$2" "$1.txt"; } ||
    fail "the copy was not caught (exit $code)" "$1.txt"
  echo "  caught: exits $code at \"$(grep -Fm1 "$2" "$1.txt")\""
}

echo "== the pool goes on without a descriptor left"
PROGRAM="$REPO/bench/descriptors_gone.iyi"
build plain "$PROGRAM"
build optimized "$PROGRAM" --release
for name in plain optimized; do
  run "$name"
  holds "$name" || fail "$name (exit $code)" "$name.txt"
  echo "  $name: $(sed -n 2p "$name.txt") descriptors taken, 2,000 tasks answered"
done

echo "== failure proof: a worker that makes its own poller ends the program"
mkdir -p src-own/iyi
cp "$REPO"/src/iyi/*.iyi src-own/iyi/
awk '
  /^  def self\.grow : Nil$/ { inside = 1; defs++ }
  inside && /^      if port < 0$/ { skip = 1; starts++ }
  !skip { print }
  skip && /^      word\(pointerof\(@@waits_in\)\)\.value\.set\(/ { skip = 0; ends++ }
  /^  end$/ { inside = 0 }
  END { exit !(defs == 1 && starts == 1 && ends == 1) }' \
  "$REPO/src/iyi/concurrency.iyi" > src-own/iyi/concurrency.iyi || fail "the refusal in grow is missing or ambiguous"
build own "$PROGRAM"
case "$(uname -s)" in
  Darwin) caught own "kqueue failed" ;;
  *) caught own "epoll_create1 failed" ;;
esac

if [ "$(uname -s)" = Linux ]; then
  echo "== a first collection without a descriptor left"
  cat > first.iyi <<'IYI'
@[Unsafe("opens descriptors by hand")]
module first

lib LibOpen
  fun open(path : UInt8*, oflag : Int32, ...) : Int32
end

def collected : Nil
  list = Array(String).new(100) { |i| "item #{i}" }
  while LibOpen.open("/dev/null", 0) >= 0
  end
  IyiMark.collect
  again = Array(String).new(10_000) { |i| "other #{i}" }
  puts list.sum(&.size), again.size
end

collected
IYI
  build first first.iyi
  run first
  { [ "$code" -eq 0 ] && [ "$(tr '\n' ' ' < first.txt)" = "690 10000 " ]; } || fail "the first collection (exit $code)" first.txt
  echo "  the list is whole"

  echo "== failure proof: a collection that needs /proc/self/maps ends the program"
  mkdir -p src-maps/iyi
  cp "$REPO"/src/iyi/*.iyi src-maps/iyi/
  awk '
    /^            return stack_end_by_page\(ARGV_UNSAFE\.address\)$/ {
      print "            fatal(\"iyi: /proc/self/maps unreadable\\n\")"; hits++; next
    }
    { print }
    END { exit hits != 1 }' \
    "$REPO/src/iyi/prelude.iyi" > src-maps/iyi/prelude.iyi || fail "the stack's end by page is missing or ambiguous"
  build maps first.iyi
  caught maps "/proc/self/maps unreadable"
fi

echo "descriptors gone: every step held"

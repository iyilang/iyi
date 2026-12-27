#!/usr/bin/env bash
# std/digest's ValueBarrier is an empty inline asm on x86_64 and aarch64 and a volatile load everywhere else; wasm32 is the one
# target CI builds where the load is the real branch. A --release module has to keep that load in X25519's ladder (two) and in
# ML-KEM's decapsulation (one), which is read off the module itself: a copy of the library whose barrier hands its value back
# has that many loads fewer in each. The program answers as RFC 7748 and FIPS 203's implicit rejection do, under wasmtime.
# bench/std_digest_exercise.sh holds the same branch, built on x86_64 in the asm's place.
#
#   IYI=... WASI_SDK_PATH=... WASMTIME=... bash bench/wasm_value_barrier.sh
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WASMTIME="${WASMTIME:-$HOME/.wasmtime/bin/wasmtime}"
OBJDUMP="${WASI_SDK_PATH:-/opt/wasi-sdk}/bin/llvm-objdump"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-barrier.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
for tool in "$IYI" "$WASMTIME" "$OBJDUMP"; do
  [ -x "$tool" ] || { echo "missing executable: $tool" >&2; exit 1; }
done

cat > "$WORK/barrier.iyi" <<'IYI'
@[Unsafe("its hex helpers read strings' bytes through to_unsafe")]
module barrier

import std/curve25519::{X25519}
import std/mlkem::{MlKem768, MlKem768PrivateKey}
import std/digest::{SHAKE256}

def b(hex : String) : Array(UInt8)
  p = hex.to_unsafe
  Array(UInt8).new(hex.bytesize // 2) do |i|
    hi = p[i * 2].to_i32
    lo = p[i * 2 + 1].to_i32
    hi = hi >= 97 ? hi - 87 : hi - 48
    lo = lo >= 97 ? lo - 87 : lo - 48
    (hi * 16 + lo).to_u8
  end
end

def hex(s : String) : String
  p = s.to_unsafe
  String.build { |io| s.bytesize.times { |i| io << "0123456789abcdef"[p[i].to_i32 >> 4] << "0123456789abcdef"[p[i].to_i32 & 15] } }
end

alice = b("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
bob = b("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
raise "x25519" unless hex(X25519.shared(alice, X25519.public_key(bob)).or_panic) == "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
seed = Array(UInt8).new(64) { |i| i.to_u8 }
key = MlKem768PrivateKey.from_seed(seed)
sent = MlKem768.encapsulate(key.encapsulation_key, Array(UInt8).new(32, 7_u8)).or_panic
raise "mlkem accepted" unless key.decapsulate(sent[0]).or_panic == sent[1]
bad = sent[0].dup
bad[500] = bad[500] ^ 1_u8
raise "mlkem rejected" unless key.decapsulate(bad).or_panic == SHAKE256.new.update(seed[32, 32]).update(bad).read(32)
puts "ValueBarrier's fallback holds on wasm32"
IYI

mkdir -p "$WORK/bare/std"
awk '/^    \{% if flag\?\(:x86_64\) \|\| flag\?\(:aarch64\) %\}$/ { print "    {% if true %}"; inside = 1; next }
     inside && /asm\(""/ { changed++; next }
     /\{% else %\}/ { inside = 0 }
     { print }
     END { if (changed != 2) exit 1 }' "$REPO/src/std/digest.iyi" > "$WORK/bare/std/digest.iyi" ||
  { echo "the copy does not open both of ValueBarrier's methods, so this proves nothing" >&2; exit 1; }

IYI_PATH="$REPO/src" "$IYI" build --release --target wasm32-wasi -o "$WORK/barrier" "$WORK/barrier.iyi"
IYI_PATH="$WORK/bare:$REPO/src" "$IYI" build --release --target wasm32-wasi -o "$WORK/bare.out" "$WORK/barrier.iyi"
"$WASMTIME" "$WORK/barrier" | grep -qx "ValueBarrier's fallback holds on wasm32"

# The loads of a function: loads MODULE NAME INSTRUCTION
loads() {
  "$OBJDUMP" -d "$1" 2>/dev/null | head -c 40000000 | awk -v name="$2" -v op="$3" '
    /^[0-9a-f]+ <.*>:$/ { inside = index($0, name) > 0; found += inside; next }
    inside && index($0, "\t" op "\t") { n++ }
    END { if (found == 0) { print "none"; exit }; print n + 0 }'
}
failed=0
kept() { # NAME INSTRUCTION WANTED
  local with without
  with="$(loads "$WORK/barrier" "$1" "$2")"
  without="$(loads "$WORK/bare.out" "$1" "$2")"
  if [ "$with" = none ] || [ "$without" = none ] || [ $((with - without)) -ne "$3" ]; then
    echo "$1: $with of $2 with the barrier and $without without it, not $3 more"
    failed=1
  else
    echo "$1: $3 of its $with $2 are the barrier's"
  fi
}
kept 'CurveLadder::x25519' i64.load 2
kept 'MlKem768PrivateKey#decapsulate' i32.load8_u 1
exit "$failed"

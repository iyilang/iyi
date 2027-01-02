# The runtime's own gates with programs the self-hosted compiler builds (selfhost_runtime_1_exercise, _2 and _3, which
# source this file from their own directory and name the gates).
#
# The collector's gates and the threads' build their programs with bin/iyi, the hosted compiler: a program of the self-hosted one
# was run by none of them before 28 December 2026, and three of theirs asked for garbage its --release does not allocate. Here
# each runs whole, its broken copies of the runtime included, with the compiler built from this checkout and --release on every
# build. What needs a switch or a target that was removed in 0.23.0 is not asked of it, and the gate says so
# (bench/lib/removed.sh).
#
# Two of the runtime's gates stay the hosted compiler's alone: spawn_eligible.sh, whose broken copies are the compiler's own
# (IYI_SPAWN_BROKEN) and which reads the LLVM IR of three targets, and array_tbaa.sh, which is about LLVM's alias metadata.
#
# Sourced: REPO is set. Defines runtime_setup, runtime_gate, runtime_proof and runtime_verdict.
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
HOSTED="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
PATHS=:
[ "$HOST_OS" = windows ] && PATHS=";"
. "$REPO/bench/lib/mutation.sh"
export IYI_PATH="$REPO_NATIVE/src"
status=0

build_port() { # name, --release for the one that builds a gate's hundred programs
  gate_run "$HOSTED" build "${@:2}" -o "$WORK_NATIVE/$1$EXE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/$1.log" 2>&1 || {
    echo "  $1 did not build:"; tail -20 "$WORK/$1.log"; return 2
  }
}

# The compiler, and that IYI_OPTS is what puts --release on the builds of a gate that does not ask for it.
runtime_setup() {
  local answer
  echo "== the compiler, built from this checkout"
  build_port port --release || exit 1
  "$WORK/port$EXE" --version | head -1 | sed 's/^/  /'
  printf '%s\n' '{% if flag?(:release) %}' '  puts "release"' '{% else %}' '  puts "default"' '{% end %}' > "$WORK/tier.iyi"
  IYI_OPTS=--release "$WORK/port$EXE" build --no-color -o "$WORK_NATIVE/tier$EXE" "$WORK_NATIVE/tier.iyi" > "$WORK/tier.log" 2>&1
  answer="$("$WORK/tier$EXE" 2>&1 | tr -d '\r')"
  [ "$answer" = release ] || { echo "FAIL: IYI_OPTS=--release does not reach a build: '$answer'"; tail -5 "$WORK/tier.log"; exit 1; }
}

runtime_gate() { # gate, its arguments
  local gate="$1" log="$WORK/gate.log" started="$SECONDS" code
  shift
  echo "== bench/$gate.sh${1:+ $1}"
  IYI="$WORK_NATIVE/port$EXE" IYI_OPTS=--release GATE_RUN_LIMIT=3600 gate_run bash "$REPO/bench/$gate.sh" "$@" > "$log" 2>&1
  code=$?
  if [ "$code" -ne 0 ]; then
    echo "FAIL: bench/$gate.sh${1:+ $1} with the self-hosted compiler's programs (exit $code):"; tail -80 "$log"; status=1
    return
  fi
  grep 'not asked: ' "$log" | sort -u
  echo "  every check held, $((SECONDS - started)) s"
}

# A copy of the compiler that is broken, held to one program of a gate: the program ends at the sentence VERDICT, a regular
# expression, begins with. RUNTIME names a changed copy of the runtime to build with.
program_fails() { # program, verdict, flags of the build
  local program="$1" verdict="$2"
  shift 2
  build_port mutant || return 2
  IYI_PATH="${RUNTIME:+$(native_path "$RUNTIME")$PATHS}$REPO_NATIVE/src" "$WORK/mutant$EXE" build --no-color --release "$@" \
    -o "$WORK_NATIVE/broken$EXE" "$REPO_NATIVE/bench/$program.iyi" > "$WORK/broken.log" 2>&1 || {
    echo "  bench/$program.iyi did not build:"; tail -5 "$WORK/broken.log"; return 2
  }
  timeout -k 5 300 "$WORK/broken$EXE" > "$WORK/broken.out" 2>&1 && return 0
  grep -m1 -E "^$verdict" "$WORK/broken.out" | cut -c1-200 | grep . && return 1
  echo "  the program failed for something else:"; tail -5 "$WORK/broken.out"; return 2
}

runtime_verdict() {
  [ "$status" -eq 0 ] || { echo "FAIL: the runtime with programs of the self-hosted compiler"; exit 1; }
  echo "== the runtime's gates, with programs of the self-hosted compiler: every check held"
}

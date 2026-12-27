#!/usr/bin/env python3
"""typed_defs.py TOOL WORKDIR: typing stays linear in how deep calls nest.

A def body typed twice at each level is typed 2^depth times at the bottom: every program of ours still gives the right
answer, and one written by somebody else takes minutes. So this counts, not times: `iyi-compile-native --probe-phase`
prints how many def bodies it typed. Each shape below is a chain of defs, generated 10, 14 and 18 deep. The bodies the
last four levels add may be a little more than the four before them added (a quadratic shape adds 1.4 times as many),
never the 16 times of a doubling, nor the 2 of one that doubles every fourth level. Before that every shape is counted
4, 6 and 8 deep, where a doubling takes a second.

The shapes of KNOWN do double, where the hosted compiler is linear. They are counted 4, 6 and 8 deep only, and may not
grow faster than KNOWN says; one that grows slower than that has been repaired, and its row goes.

A call keeps the writes its typing makes to variables around it, to make them again. Those are counted too ("kept writes"):
in KEPT, a chain of defs in the pass of a caller that settles, they may grow with the levels times the bodies, not double.

typed_defs.py --count TOOL PROGRAM...: the count of each program, for a comparison of two compilers.
"""
import os
import re
import subprocess
import sys

DEPTHS = (10, 14, 18)
LIMIT = 1.6
KNOWN_DEPTHS = (4, 6, 8)
# How many times the bodies of two levels the next two levels add.
KNOWN = {
    "a block that writes the local it widens": 4.1,
    "a block that reads the local a later write widens": 4.1,
    "a loop": 4.1,
    "a generic def": 4.1,
    "a closure in a block": 9.5,
}
SECONDS = 120
# The kept writes grow as the third power of the depth, by 1.5 here; what doubles per level grows 4 times.
KEPT_DEPTHS = (8, 10, 12)
KEPT_LIMIT = 2.0

HEAD = """def run(&)
  yield
  1
end

def pass_on(&)
  run { yield }
end

def give(& : -> T) : T forall T
  yield
end

def keep(&b : -> Int32) : Int32
  b.call
end
"""

# {0} is the level, {1} the next one; the last level calls `last`.
SHAPES = {
    "a call": """def f{0} : Int32
  r : Int32 | Nil = nil
  r = f{1}
  r || 0
end
""",
    "a call in a block": """def f{0} : Int32
  r : Int32 | Nil = nil
  run {{ r = f{1} }}
  r || 0
end
""",
    "a call with a block": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  r = f{1} {{ yield }}
  r || 0
end
""",
    "a block that reads its writer's local": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  x = {0}
  r = f{1} {{ x; yield }}
  r || 0
end
""",
    "a block that writes the local it widens": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  x = {0}
  r = f{1} {{ r = 1; x; yield }}
  r || 0
end
""",
    "a block that reads the local a later write widens": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  r = f{1} {{ r; yield }}
  r || 0
end
""",
    "a value for the block, and the local written": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  j = yield
  r = f{1} {{ r = nil; j }}
  if x = r
    return x
  end
  0
end
""",
    "a value for the block, and the local read": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  j = yield
  r = f{1} {{ r; j }}
  if x = r
    return x
  end
  0
end
""",
    "a call in a block that reads the local": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  j = yield
  r = run {{ r; f{1} {{ 1 }} }}
  if x = r
    return x
  end
  j
end
""",
    "blocks in blocks": """def f{0}(&) : Int32
  r : Int32 | String = "s"
  run do
    pass_on {{ r = f{1} {{ r; yield }} }}
  end
  r.is_a?(Int32) ? r : 0
end
""",
    "a block whose value is a free variable": """def f{0} : Int32
  r : Int32 | Nil = nil
  r = give {{ f{1} &+ (r || 0) }}
  r || 0
end
""",
    "a loop": """def f{0}(&) : Int32
  r = nil
  i = 0
  while i < 2
    i &+= 1
    r = f{1} {{ r; yield }}
  end
  r || 0
end
""",
    "a generic def": """def f{0}(x : T, &) : Int32 forall T
  r : T | Int32 | Nil = nil
  r = f{1}(x) {{ r; yield }}
  r.is_a?(Int32) ? r : 0
end
""",
    "a closure in a block": """def f{0}(&) : Int32
  r : Int32 | Nil = nil
  x : Int32 | String = "s"
  run do
    g = -> {{ x.is_a?(Int32) }}
    r = f{1} {{ r; g.call; yield }}
    x = 1
  end
  r || 0
end
""",
    "a block its def keeps": """def f{0} : Int32
  r : Int32 | Nil = nil
  r = keep {{ f{1} &+ 1 }}
  r || 0
end
""",
}

KEPT = """def f{0}(&)
  x = nil
  i = 0
  while i < 1
    i &+= 1
    f{1} {{ yield }}
    x = 1
  end
  x
end
"""


def kept_program(depth):
    levels = "\n".join(KEPT.format(n, n + 1) for n in range(depth))
    last = "def f%d(&)\n  yield\nend\n" % depth
    main = """
def caller : Int32
  a : Int32 | Float64 | Nil = nil
  b : Int32 | Nil = 1
  f0 { a; a = b; b = nil }
  a = 2.5
  f0 { a; a = b }
  a.is_a?(Int32) ? a : 0
end

caller
"""
    return levels + "\n" + last + main


def program(shape, depth):
    text = SHAPES[shape]
    generic, block = "forall T" in text, "(&)" in text or ", &)" in text
    last = "def f%d%s : Int32%s\n%s  1\nend\n" % (
        depth,
        "(x : T, &)" if generic else "(&)" if block else "",
        " forall T" if generic else "",
        "  yield\n" if block else "",
    )
    levels = "\n".join(text.format(n, n + 1) for n in range(depth))
    calls = ["f0(1)", 'f0("s")'] if generic else ["f0"]
    return HEAD + "\n" + levels + "\n" + last + "".join("\n%s%s\n" % (c, " { 2 }" if block else "") for c in calls)


def count(tool, path, out, prelude, what="typed defs"):
    """The bodies TOOL typed for the program at PATH (or the writes it kept), or why there is no count."""
    command = [tool, path, "-o", out, "--pipeline", "typed", "--probe-phase"] + (["--prelude"] if prelude else [])
    try:
        ran = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=SECONDS)
    except subprocess.TimeoutExpired:
        return None, "not typed within %d s" % SECONDS
    text = ran.stdout.decode("utf-8", "replace")
    counts = [int(n) for n in re.findall(r"^%s: (\d+)\r?$" % what, text, re.M)]
    if ran.returncode or not counts:
        return None, "exit %d: %s" % (ran.returncode, text.strip()[-400:])
    return sum(counts), None


def main():
    if len(sys.argv) > 3 and sys.argv[1] == "--count":
        for path in sys.argv[3:]:
            bodies, why = count(sys.argv[2], path, os.devnull, True)
            print("%s %s" % (bodies if why is None else why, path))
        return 0
    tool, work = sys.argv[1:3]
    wrong = 0
    # Less deep first: what doubles is seen there in a second, and never typed 18 deep.
    for depths in (KNOWN_DEPTHS, DEPTHS):
        for shape in SHAPES:
            if depths is DEPTHS and shape in KNOWN:
                continue
            found = []
            for depth in depths:
                path = os.path.join(work, "typed_defs_%d.iyi" % depth)
                with open(path, "w", newline="\n") as f:
                    f.write(program(shape, depth))
                bodies, why = count(tool, path, os.path.join(work, "typed_defs.out"), False)
                if why and why.startswith("not typed within"):
                    print("  decisive: %s, %d deep: %s" % (shape, depth, why))
                    return 1
                if why:
                    print("  %s, %d deep: no count: %s" % (shape, depth, why))
                    return 2
                found.append(bodies)
            growth = (found[2] - found[1]) / max(found[1] - found[0], 1)
            limit = KNOWN.get(shape, LIMIT)
            verdict = "%s: %d, %d and %d bodies at %d, %d and %d levels, growth %.1f" % ((shape,) + tuple(found) + depths + (growth,))
            if growth > limit:
                print("  decisive: %s, over %.1f" % (verdict, limit))
                return 1
            if shape in KNOWN and growth <= LIMIT:
                print("  %s: it no longer doubles, take its row out of KNOWN" % verdict)
                wrong = 1
            else:
                print("  %s%s" % (verdict, ", known to double" if shape in KNOWN else ""))
    found = []
    for depth in KEPT_DEPTHS:
        path = os.path.join(work, "typed_defs_kept_%d.iyi" % depth)
        with open(path, "w", newline="\n") as f:
            f.write(kept_program(depth))
        writes, why = count(tool, path, os.path.join(work, "typed_defs.out"), False, "kept writes")
        if why:
            print("  the writes calls keep, %d deep: %s" % (depth, "decisive: " + why if why.startswith("not typed within") else "no count: " + why))
            return 1 if why.startswith("not typed within") else 2
        found.append(writes)
    growth = (found[2] - found[1]) / max(found[1] - found[0], 1)
    verdict = "the writes calls keep: %d, %d and %d at %d, %d and %d levels, growth %.1f" % (tuple(found) + KEPT_DEPTHS + (growth,))
    if growth > KEPT_LIMIT:
        print("  decisive: %s, over %.1f" % (verdict, KEPT_LIMIT))
        return 1
    print("  " + verdict)
    return wrong


if __name__ == "__main__":
    sys.exit(main())

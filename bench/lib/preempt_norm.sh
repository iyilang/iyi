# Shared by the lowering gates: preempt_norm HOSTED.ll OUT writes a hosted module carrying preemption checks as the
# port's oracle text. On top of CALL_TYPES (bench/lib/lower_oracle.sh, which the caller sources), an inline asm call
# gets its function type, and its call-site attribute group is written inline as a bracketed list, the two forms the
# port's printer writes and its parser reads. Sourced, not run; needs $PY.
preempt_norm() {
  awk "$CALL_TYPES" "$1" | "$PY" -c '
import re, sys
text = sys.stdin.read()
groups = {}
for line in text.splitlines():
    m = re.match(r"attributes (#\d+) = \{ (.*) \}$", line)
    if m:
        groups[m.group(1)] = re.findall(r"\S+\([^)]*\)|\"[^\"]*\"(?:=\"[^\"]*\")?|\S+", m.group(2))
call = re.compile(r"^(\s+(?:%\S+ = )?call )(\S+) asm ((?:sideeffect )?)(\"(?:[^\"\\\\]|\\.)*\", \"(?:[^\"\\\\]|\\.)*\")\((.*)\)(?: (#\d+))?$")
out = []
for line in text.splitlines():
    m = call.match(line)
    if m:
        args = m.group(5)
        types = ", ".join(a.split(" ")[0] for a in args.split(", ")) if args else ""
        line = m.group(1) + m.group(2) + " (" + types + ") asm " + m.group(3) + m.group(4) + "(" + args + ")"
        if m.group(6):
            line += " [" + ", ".join(groups[m.group(6)]) + "]"
    out.append(line)
sys.stdout.buffer.write(("\n".join(out) + "\n").encode())
' > "$2"
}

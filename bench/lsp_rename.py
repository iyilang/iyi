#!/usr/bin/env python3
"""Every place a rename writes to, for the ways a def is called.

    lsp_rename.py DIR

DIR holds bin/iyi and its library. In each program below the places the new name belongs at are written «so»; the rename is
asked at every one of them and must answer these places and no other. A def called with a default left out, a splat or a named
argument is reached through one the compiler makes, whose place is the `def` keyword's: the hosted compiler's server writes the
new name there. One that ends in REFUSED must be refused at its place. Exits 1 when an answer is another."""
import os
import re
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from selfhost_lsp_compare import EXE, Server, uri_of  # noqa: E402

PROGRAMS = {
    "a default left out": """
def «add»(a : Int32, b : Int32 = 2) : Int32
  a + b
end
puts «add»(1), «add»(1, 2)
""",
    "named arguments": """
def «add»(a : Int32, b : Int32) : Int32
  a + b
end
puts «add»(b: 1, a: 2), «add»(1, 2)
""",
    "a splat and a double splat": """
def «all»(*a : Int32, **b) : Int32
  a[0] + b[:x]
end
puts «all»(1, 2, x: 3)
""",
    "a block": """
def «each»(a : Int32 = 1, & : Int32 -> Int32) : Int32
  yield a
end
puts «each» { |x| x }
""",
    "a class's own method": """
class A
  def self.«made»(a : Int32 = 1) : Int32
    a
  end
end
puts A.«made»
""",
    "a generic and what inherits it": """
class A(T)
  def «read»(a : Int32 = 1) : Int32
    a
  end
end
class B < A(Int32)
end
puts A(String).new.«read», B.new.«read»(a: 2)
""",
    "a module's": """
module M
  def «read»(a : Int32 = 1) : Int32
    a
  end
end
class A
  include M
end
puts A.new.«read»
""",
    "a private def": """
private def «add»(a : Int32 = 1) : Int32
  a
end
puts «add»
""",
    "a setter": """
class A
  def «size»=(a : Int32) : Int32
    a
  end
end
A.new.«size» = 1
""",
    "letters beyond ASCII before it": """
class Çay
  def «demle»(ş : Int32 = 1) : Int32
    ş
  end
end
"😀ığ"; puts Çay.new.«demle», "日本", Çay.new.«demle»(ş: 2)
""",
    "a local beyond ASCII": """
"😀"; «ölçü» = 1
"ğ"; puts «ölçü», «ölçü» + 1
""",
    "a member's question: REFUSED": """
enum E
  Red
  Blue
end
puts E::Red.«red?»
""",
}
MARK = re.compile("«([^»]*)»")


def units(text):
    return len(text.encode("utf-16-le")) // 2


def marked(source):
    """The text without its marks, and where each mark was: line, first and last UTF-16 unit."""
    lines, places = [], []
    for number, line in enumerate(source.split("\n")):
        plain = ""
        at = 0
        for mark in MARK.finditer(line):
            plain += line[at:mark.start()]
            places.append((number, units(plain), units(plain + mark.group(1))))
            plain += mark.group(1)
            at = mark.end()
        lines.append(plain + line[at:])
    return "\n".join(lines), places


def main():
    failed = 0
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    with tempfile.TemporaryDirectory() as made:
        root = os.path.realpath(made)
        server = Server(os.path.join(os.path.abspath(sys.argv[1]), "bin", "iyi" + EXE), root)
        for number, (name, source) in enumerate(PROGRAMS.items()):
            text, places = marked(source.lstrip("\n"))
            path = os.path.join(root, f"rename_{number}.iyi")
            uri = uri_of(path)
            with open(path, "w", encoding="utf-8", newline="\n") as file:
                file.write(text)
            told = server.open(uri, text)
            wanted = [] if name.endswith("REFUSED") else sorted(places)
            for line, first, _ in places:
                answer = server.ask("textDocument/rename", {"textDocument": {"uri": uri}, "newName": "renamed",
                                                            "position": {"line": line, "character": first}})
                edits = (answer or {}).get("changes", {}).get(uri, [])
                got = sorted((edit["range"]["start"]["line"], edit["range"]["start"]["character"], edit["range"]["end"]["character"])
                             for edit in edits)
                if told or got != wanted:
                    failed += 1
                    print(f"  FAILED: {name}: asked at line {line + 1}, character {first}: {got}, not {wanted}")
                    print(f"          {told or answer}")
                    break
            else:
                print(f"  {name}: {len(wanted)} places")
        server.close()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

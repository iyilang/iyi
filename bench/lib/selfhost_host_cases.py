"""Command lines about where a project is and how its paths, lines and shells are written, for bench/selfhost_tools_compare.py
--table selfhost_host_cases: a directory with spaces, with letters past ASCII, past Windows' 260 characters, on another drive
and read-only; `\\` and `/`; CRLF sources; cmd, PowerShell, a pipe and a console. The tree is selfhost_tools_cases.py's."""
import os
import sys

from selfhost_tools_cases import KIT, MIRROR, RELEASES, TREE

WINDOWS = os.name == "nt"
DARWIN = sys.platform == "darwin"
CASES = []


def r(group, name, *runs, **kw):
    CASES.append(dict(kw, group=group, name=f"{group}: {name}", runs=[one.split(" ") if isinstance(one, str) else one for one in runs]))


def each(group, *lines, **kw):
    for line in lines:
        r(group, line if isinstance(line, str) else " ".join(line), line, **kw)


# 1. What a project is asked, wherever it is.
PROJECT = [
    ("run", ["run app/app.iyi", "run hello.iyi", "run @ROOT@/app/app.iyi", "args.iyi a", "run crash.iyi", "run --release app/app.iyi"]),
    ("build", ["build app/app.iyi", "build -o out/prog hello.iyi", "build -o @ROOT@/adir hello.iyi", ["$", "mkdir -p out; iyi build -o out/prog args.iyi; echo x | out/prog 1 '2 3'; echo $?"], "build hello.iyi", "build hello.iyi"]),
    ("affected", [["$", "cd app && iyi check --affected lib.iyi; iyi test --affected lib.iyi"], ["$", "cd app && iyi check --affected @ROOT@/app/lib.iyi" if not WINDOWS else "cd app && iyi check --affected $(cygpath -m \"$PWD\")/lib.iyi"]]),
    ("check", ["check app/app.iyi", "check err.iyi", "check -f json err.iyi", "check @ROOT@/err.iyi", "check -f json typo.iyi", "check warn.iyi", "check spawn_raw.iyi"]),
    ("test", ["test app", "test --cached app", "test --cached app", "test @ROOT@/app", "test --json tests"]),
    ("fmt", ["fmt --check ugly.iyi", "fmt ugly.iyi", "fmt --check app", "fmt --check @ROOT@/syn.iyi"]),
    ("fix", ["fix --json typo.iyi", "fix @ROOT@/typo.iyi", "fix using.iyi"]),
    ("read", ["doc app/lib.iyi", "doc --json app/lib.iyi", "vet types.iyi", "tool dependencies app/app.iyi", "tool hierarchy -e Animal types.iyi", "tool flags app", "mod context app/app.iyi", "tool unreachable types.iyi", "tool macro_code_coverage macro.iyi"]),
    ("project", ["run .", "build .", "clean --dry-run", "clean", "init", "env"]),
    ("artifact", ["build --emit-iyimod mods -o a.out app/app.iyi", "mod dump --declarations mods/lib.iyimod", "build --use-iyimod mods -o b.out app/app.iyi", ["$", "ls mods && rm -r mods"]]),
]
# No file whose bytes are not UTF-8: hosted ends on one where it reads every module (hosted-bugs.md).
SOUND = {"latin.iyi": 'puts "e"\n'}
# And none hosted does not read at all: a project that is well.
WHOLE = dict(SOUND, **{path: 'puts 1\n' for path in TREE if path.endswith(".iyi") and not path.startswith(("app/", "tests/", "hello"))}, **{path: "module user\n" for path in TREE if path.endswith(".mod") and path != "app/iyi.mod"})
PACKAGES = [["$", MIRROR]] + [["$", "cd user && " + one] for one in (
    "iyi get example.com/me/libb", "cat iyi.mod iyi.sum", "iyi run user.iyi", "iyi mod reach", "iyi mod verify", "iyi mod tidy",
    "iyi mod graph", "iyi mod why example.com/me/liba", "iyi doc example.com/me/liba", "iyi mod context user.iyi", "iyi clear_cache -v", "iyi mod verify")]
MIRRORED = {"IYI_MOD_MIRROR": "@ROOT@/mirror", "IYI_CACHE_DIR": "@ROOT@/cache"}


def everywhere(group, cache="@ROOT@/cache", **kw):
    kw["tree"] = SOUND
    mirrored = dict(MIRRORED, IYI_CACHE_DIR=cache)
    for name, lines in PROJECT:
        r(group, name, *lines, **dict(kw, cwd="proj") if name == "project" else kw)
    r(group, "packages", *PACKAGES, **dict(kw, env=dict(kw.get("env", {}), **mirrored)))
    r(group, "releases", ["$", RELEASES], ["$", KIT + "iyi mod release"], **dict(kw, env=dict(kw.get("env", {}), **mirrored)))


everywhere("spaces", root="my  project (1)")
everywhere("letters", root="çalışma şğ 日本 é")
# lld, which hosted takes where there is one, puts digits for each `%` of the name it writes to and finds no such directory.
# With the C compiler named, hosted leaves the linker to it. The port is told nothing.
everywhere("signs", root="a&b^c %TEMP% !x! 'q' $H [z] #1;2,=+@~" if WINDOWS else "a&b %x 'q' \"d\" $H [z] #1;2 *? \\b:c",
           hosted_env={"CC": "gcc"} if sys.platform == "linux" else {})
# No program is started in a directory of more than 260 characters on Windows, and a file below one has a longer name.
LONG = "/".join(["a rather long directory name that a person did not choose"] * (2 if WINDOWS else 4) + ["and its end"])
# git has its own end there, which the name of a download decides: the cache is beside the long directory.
everywhere("long path", root=LONG, cache="@ROOT@/../../../cache" if WINDOWS else "@ROOT@/cache")
# As Python opens a name of any length: the call it begins takes the path and two brackets more.
PREFIXED = r"'\\?\\' * (__import__('os').name == 'nt') + __import__('os').path.abspath(__import__('os').path.normpath("
DEEP = "/".join(["a rather long directory name that a person did not choose"] * 4)
FAR = dict({f"{DEEP}/{path}": TREE[path] for path in ("hello.iyi", "err.iyi", "typo.iyi", "ugly.iyi", "args.iyi", "app/app.iyi", "app/lib.iyi", "app/iyi.mod", "tests/ok_test.iyi")}, **{f"{DEEP}/app/a_test.iyi": "puts 1\n"})
r("long path", "files past it", *[one.split(" ") + [f"{DEEP}/{file}"] for one, file in (("run", "hello.iyi"), ("run", "app/app.iyi"), ("run --release", "hello.iyi"), ("check", "err.iyi"), ("check -f json", "err.iyi"), ("fmt --check", "ugly.iyi"), ("fmt", "ugly.iyi"), ("fmt --check", "."), ("fix", "typo.iyi"),
  ("doc", "app/lib.iyi"), ("test", "tests"), ("test", "app"), ("test --cached", "app"), ("mod context", "app/app.iyi"), ("build -o prog", "hello.iyi"), ("run", "app"), ("tool dependencies", "app/app.iyi"), ("vet", "hello.iyi"))],
  ["build", "-o", f"{DEEP}/prog", "hello.iyi"], ["build", "-o", f"{DEEP}/new/prog", "hello.iyi"], ["build", "-o", "prog", "--emit-iyimod", f"{DEEP}/mods", "app/app.iyi"], ["python", f"import shutil; shutil.rmtree({PREFIXED}'{DEEP}/mods')))"], ["init", "x", f"{DEEP}/new project"], tree=FAR)
r("long path", "a cache past it", "run hello.iyi", "build hello.iyi", "test --cached tests/ok_test.iyi", "test --cached tests/ok_test.iyi", ["$", MIRROR], ["$", "cd user && iyi get example.com/me/libb; iyi run user.iyi; iyi mod verify"], env={"IYI_CACHE_DIR": f"@ROOT@/cache/{DEEP}", "IYI_MOD_MIRROR": "@ROOT@/mirror"})
r("long path", "a temporary directory past it", ["python", f"import os; os.makedirs({PREFIXED}'{DEEP}/tmp')))"], "run hello.iyi", "test tests/ok_test.iyi", env={name: f"@ROOT@/{DEEP}/tmp" for name in ("TMPDIR", "TMP", "TEMP")})
# The user's own directory, where the cache is when nothing names one.
# Windows' is short: hosted opens no name of 260 characters, and a receipt's is 172 below the cache.
HOME = {"IYI_CACHE_DIR": None, "XDG_CACHE_HOME": None, "HOME": "@BASE@/ev Çağrı", "USERPROFILE": "@BASE@\\ev Çağrı", "LOCALAPPDATA": "@BASE@\\ev Ç"}
for name, lines in PROJECT:
    r("home", name, *lines, tree=SOUND, **(dict(cwd="proj") if name == "project" else {}), env=HOME)
r("home", "packages", *PACKAGES, env=dict(HOME, IYI_MOD_MIRROR="@ROOT@/mirror"))
LISTED = "ls -d \"$HOME\"/.cache/iyi \"$HOME\"/.iyi \"$HOME\"/yerel/iyi/cache 2>/dev/null"
for name, env in (("no LOCALAPPDATA", dict(HOME, LOCALAPPDATA=None)), ("no home", dict(HOME, HOME=None, USERPROFILE=None, LOCALAPPDATA=None)),
                  ("XDG_CACHE_HOME", dict(HOME, XDG_CACHE_HOME="@ROOT@/xdg ş")), ("home is a file", dict(HOME, HOME="@ROOT@/hello.iyi", USERPROFILE="@ROOT@\\hello.iyi", LOCALAPPDATA="@ROOT@\\hello.iyi")),
                  ("a temporary directory with a space", {"TMPDIR": "@ROOT@/tmp ş", "TMP": "@ROOT@\\tmp ş", "TEMP": "@ROOT@\\tmp ş"}),
                  ("a temporary directory that is not there", {"TMPDIR": "@ROOT@/nodir", "TMP": "@ROOT@\\nodir", "TEMP": "@ROOT@\\nodir"}),
                  ("a cache by a relative name", {"IYI_CACHE_DIR": "my cache"}), ("a cache with a slash behind", {"IYI_CACHE_DIR": "@ROOT@/cc/"}),
                  ("a cache by \\", {"IYI_CACHE_DIR": "@ROOT@\\cc\\d ş"}), ("two roots", {"IYI_PATH": os.pathsep.join(("@ROOT@/app", "@INST@/share/iyi/src"))}),
                  ("roots by \\", {"IYI_PATH": os.pathsep.join(("@ROOT@\\app\\", ".\\", "@INST@\\share\\iyi\\src"))})):
    r("home", name, "run hello.iyi", "check app/app.iyi", "test tests/ok_test.iyi", "env IYI_CACHE_DIR", "build hello.iyi", ["$", LISTED if "HOME" in env and env["HOME"] and "ev" in env["HOME"] else "ls | sort"], env=env)

# 2. Lines that end in CR LF, and a mark before the first.
CRLF = {path: text.replace("\n", "\r\n") for path, text in TREE.items() if path.endswith((".iyi", ".mod")) and text != "LATIN1"}
CRLF["latin.iyi"] = SOUND["latin.iyi"]
CRLF["text.iyi"] = 'x = "one\r\ntwo"\r\ny = <<-X\r\n  a\r\n    b\r\n  X\r\nputs x.size, y.size, y.inspect, x.inspect\r\nputs "a \\\r\n  b"\r\nz = %w(a\r\n  b)\r\nputs z.inspect\r\nputs({{ "q\r\nr" }}.size)\r\n'
CRLF["docs.iyi"] = 'module docs\r\n\r\n# One line.\r\n#\r\n# ```\r\n# one # => 1\r\n# ```\r\npub def one : Int32\r\n  1\r\nend\r\n\r\n# Of a class.\r\npub class Kept\r\n  # Its size.\r\n  getter size : Int32 = 1\r\nend\r\n'
CRLF["page.eiy"] = "<p>\r\n<% 2.times do |i| %>\r\n<b><%= i %></b>\r\n<% end %>\r\n</p>\r\n"
CRLF["page.iyi"] = 'import std/eiy::{Eiy}\r\nclass Page\r\n  Eiy.def_to_s("page.eiy")\r\nend\r\nputs Page.new.to_s.inspect\r\nputs {{ read_file("#{__DIR__.id}/page.eiy") }}.size\r\n'
CRLF["bent.iyi"] = 'if true\r\n   x=1\r\n     puts( x )   \r\n\r\n\r\n\r\n  # said  \r\nend\r\ny = <<-X\r\n    t\r\n    X\r\nputs y.inspect\r\n'
CRLF["mixed.iyi"] = 'puts 1\r\nputs 2\nputs( 3 )\r\n'
CRLF["lone.iyi"] = 'puts 1\rputs 2\r\n'
CRLF["mark.iyi"] = b'\xef\xbb\xbfmodule mark\r\n\r\nputs  "marked"\r\n'
CRLF["mark2.iyi"] = b'\xef\xbb\xbfputs "marked".nope\n'
CRLF["wide16.iyi"] = 'puts "w"\r\n'.encode("utf-16")
CRLF["tail.iyi"] = 'puts 1\r\n\r\n\r\n'
CRLF["noend.iyi"] = 'puts( 1 )'
CRLF["comment.iyi"] = '#!/usr/bin/env iyi\r\nputs __LINE__\r\n# last\r'
for name, lines in PROJECT:
    r("CRLF", name, *lines, **(dict(cwd="proj") if name == "project" else {}), tree=CRLF)
FILES = "text docs page bent mixed lone mark mark2 wide16 tail noend comment ugly typo using chars raw marked spawn_old must old crash".split()
for file in FILES:
    r("CRLF", file, f"run {file}.iyi", f"check -f json {file}.iyi", f"fmt --check {file}.iyi", ["$", f"cp {file}.iyi was.iyi; iyi fmt {file}.iyi; od -c {file}.iyi | head -40; mv was.iyi {file}.iyi"], f"fix {file}.iyi", ["$", f"od -c {file}.iyi | head -60"], tree=CRLF)
r("CRLF", "doc and context", "doc docs.iyi", "doc --json docs.iyi", "mod context docs.iyi", "tool dependencies page.iyi", tree=CRLF)
r("CRLF", "standard input", ["$", "printf 'puts( 1 )\\r\\nputs 2\\r\\n' | iyi fmt - | od -c"], ["$", "printf 'puts gets\\r\\n' | iyi run --stdin-filename x.iyi"], ["$", "printf 'a\\r\\nb\\r\\n' > in; iyi run args.iyi < in | od -c"])
r("CRLF", "manifests", ["$", MIRROR], ["$", "cd user && printf 'module user\\r\\n\\r\\nrequire (\\r\\n  example.com/me/liba v0.1.0\\r\\n)\\r\\n' > iyi.mod; iyi mod tidy --check; iyi mod tidy; od -c iyi.mod; iyi run user.iyi"],
  ["$", "cd user && printf 'module user\\r\\n\\r\\nrequire example.com/me/liba v0.1.0\\r\\n' > iyi.mod; iyi mod tidy; od -c iyi.mod; sed -i 's/$/\\r/' iyi.sum; iyi mod verify; iyi get example.com/me/libb; od -c iyi.mod; od -c iyi.sum | tail -20; iyi run user.iyi"], env=MIRRORED)

# 3. Read-only.
r("read-only", "a source", ["$", "chmod a-w ugly.iyi typo.iyi"], "fmt ugly.iyi", "fix typo.iyi", "fmt --check ugly.iyi", "run ugly.iyi", ["$", "chmod u+w ugly.iyi typo.iyi; cat ugly.iyi typo.iyi"])
r("read-only", "a manifest", ["$", MIRROR], ["$", "cd user && chmod a-w iyi.mod && iyi get example.com/me/libb; cat iyi.mod; ls; iyi mod tidy; chmod u+w iyi.mod"], env=MIRRORED)
r("read-only", "an output", "build -o prog.exe hello.iyi" if WINDOWS else "build -o prog hello.iyi", ["$", "chmod a-w prog*; iyi build -o prog args.iyi; echo $?; chmod u+w prog*; ls"], ["$", "echo t > notes.exe; chmod a-w notes.exe; iyi build -o notes.exe hello.iyi; echo $?; ls -l notes.exe | cut -c1-10"])
if WINDOWS:
    DENY = 'icacls "@ROOT@\\shut" /inheritance:r /grant:r "%USERNAME%:(OI)(CI)RX" >nul'
    ALLOW = 'icacls "@ROOT@\\shut" /reset /t >nul'
else:
    DENY, ALLOW = None, None
SHUT = {"shut/hello.iyi": 'puts "hi"\n', "shut/ugly.iyi": "puts( 1 )\n", "shut/typo.iyi": TREE["typo.iyi"], "shut/iyi.mod": "module shut\n", "shut/shut.iyi": "module shut\n\nputs 1\n", "shut/a_test.iyi": "puts 1\n"}
# `clean` goes by the names of its records, which hold the place of the tree: two outputs come in one order or the other.
CLEAN = "iyi clean > ../cleaned; left=$?; sort ../cleaned; rm ../cleaned; ( exit $left )"
r("read-only", "a directory", ["cmd", DENY] if WINDOWS else ["$", "chmod a-w shut shut/*"], *[["$", "cd shut && " + one + "; echo $?"] for one in (
    "iyi run hello.iyi", "iyi build hello.iyi", "iyi run --release hello.iyi", "iyi check shut.iyi", "iyi fmt ugly.iyi", "iyi fix typo.iyi", "iyi test .", "iyi mod tidy", "iyi run .", "iyi build .",
    "iyi build --emit-iyimod mods hello.iyi", "iyi init x sub", CLEAN, "iyi get example.invalid/a/b", "iyi build -o ../out hello.iyi", "iyi build -o sub/out hello.iyi", "ls")],
  ["cmd", ALLOW] if WINDOWS else ["$", "chmod -R u+w shut"], tree=SHUT, env={"http_proxy": "http://127.0.0.1:1", "https_proxy": "http://127.0.0.1:1"})
r("read-only", "the cache", ["cmd", DENY] if WINDOWS else ["$", "chmod a-w shut"], "run hello.iyi", "build hello.iyi", "check hello.iyi", "test tests/ok_test.iyi", "clear_cache", ["cmd", ALLOW] if WINDOWS else ["$", "chmod -R u+w shut"], tree=SHUT, env={"IYI_CACHE_DIR": "@ROOT@/shut"})
r("read-only", "a cache below it", ["cmd", DENY] if WINDOWS else ["$", "chmod a-w shut"], "run hello.iyi", "build hello.iyi", "env IYI_CACHE_DIR", ["cmd", ALLOW] if WINDOWS else ["$", "chmod -R u+w shut"], tree=SHUT, env={"IYI_CACHE_DIR": "@ROOT@/shut/cc"})
# A program that runs is a file that may not be written on Windows; elsewhere its text is busy.
SLEEPS = {"sleeps.iyi": 'puts "up"\nSTDOUT.flush\nsleep(4000)\nputs "down"\n', "other.iyi": 'puts "other"\n'}
# Until it runs: a Mac looks at a new program before it lets it, for seconds when it has much to do.
UP = "for i in $(seq 100); do [ -s said ] && break; sleep 0.1; done; "
r("busy", "a build over a program that runs", "build -o prog sleeps.iyi", ["$", "./prog > said & " + UP + "iyi build -o prog other.iyi; echo $?; wait; cat said; ./prog; ls | grep prog"], tree=SLEEPS)
r("busy", "clean while a program runs", "build -o prog sleeps.iyi", ["$", "./prog > said & " + UP + "iyi clean; echo $?; wait; cat said; rm said; ls | grep prog"], tree=SLEEPS)

# 4. How a path is written.
if WINDOWS:
    each("spelled", "run app\\app.iyi", "run .\\app\\app.iyi", "run ./app\\app.iyi", "run app//app.iyi", "run APP\\APP.IYI", "run Hello.Iyi", "run @ROOT@\\app\\app.iyi", "check app\\..\\err.iyi", "check @ROOT@\\err.iyi", "check -f json @ROOT@\\err.iyi",
         "check -f json .\\err.iyi", "check \\\\?\\@ROOT@\\err.iyi", "run \\\\?\\@ROOT@\\app\\app.iyi", "run \\\\.\\@ROOT@\\hello.iyi", "test .\\app\\", "test app\\", "test @ROOT@\\app\\", "test --json .\\tests", "test APP", "fmt --check .\\app\\", "fmt --check APP", "fmt .\\ugly.iyi",
         "fmt UGLY.IYI", "fix .\\typo.iyi", "fix TYPO.iyi", "doc .\\app\\lib.iyi", "doc app\\lib", "doc --package app\\", "vet .\\types.iyi", "tool dependencies .\\app\\app.iyi", "tool dependencies @ROOT@\\app\\app.iyi", "mod context .\\app\\app.iyi", "mod context APP\\app.iyi",
         "build -o .\\out\\p.exe hello.iyi", "build -o out\\ hello.iyi", "build -o .\\p hello.iyi", "build -o p.EXE hello.iyi", "build -o p.com hello.iyi", "build -o p.x hello.iyi", "build -o p. hello.iyi", "build -o @ROOT@\\sub\\..\\p hello.iyi", "build -o NUL hello.iyi", "build -o CON hello.iyi",
         "run NUL", "run CON.iyi", "check NUL.iyi", "build .\\app\\app.iyi", "init example.com/x/y .\\new\\", "init y new\\dir", "init y C:nope", "mod tidy",
         "check --exclude-warnings .\\app old.iyi", "check --exclude-warnings @ROOT@\\ old.iyi", "check --exclude-warnings OLD.iyi old.iyi", "mod dump mods\\x.iyimod", "tool hierarchy .\\types.iyi", "tool implementations -c types.iyi:14:8 types.iyi", "tool implementations -c .\\types.iyi:14:8 types.iyi",
         "tool implementations -c @ROOT@\\types.iyi:14:8 types.iyi", "tool context -c @ROOT@\\types.iyi:14:8 types.iyi", "tool implementations -c TYPES.iyi:14:8 types.iyi", ".\\hello.iyi", "HELLO.IYI", "@ROOT@\\hello.iyi", "run app\\", "run .\\proj", "build proj\\", "check C:hello.iyi", "run hello", "run app\\app")
    r("spelled", "a drive in lower case, and a root with no drive", ["cmd", "set R=@ROOT@& call iyi run c:%R:~2%\\app\\app.iyi & call iyi check c:%R:~2%\\err.iyi & call iyi check %R:~2%\\err.iyi & call iyi run %R:~2%\\app\\app.iyi"])
    for name, file in (("\\", ".\\app\\lib.iyi"), ("another case", "APP\\LIB.iyi"), ("a whole path", "@ROOT@\\app\\lib.iyi"), ("/", "app/lib.iyi")):
        r("spelled", f"--affected with {name}", ["cmd", f"cd app & iyi check --affected ..\\{file} & iyi test --affected ..\\{file}" if file[0] != "@" else f"cd app & iyi check --affected {file} & iyi test --affected {file}"])
        r("spelled", f"--affected from above with {name}", f"check --affected {file}", f"test --affected {file}", tree=WHOLE)
    r("spelled", "a directory entered in another case", ["cmd", "cd /d @ROOT@\\APP && iyi run app.iyi & iyi check --affected lib.iyi & iyi test & iyi mod tidy & iyi doc lib.iyi & iyi build app.iyi & cd"])
    r("spelled", "a directory by its short name", ["cmd", 'cd /d @ROOT@ && mkdir "a longer name" && copy hello.iyi "a longer name" >nul && copy err.iyi "a longer name" >nul && for %i in ("a longer name") do cd %~si && iyi run hello.iyi & iyi check err.iyi & iyi build hello.iyi & dir /b'])
    r("spelled", "a junction", ["cmd", "mklink /J way app >nul & iyi run way\\app.iyi & iyi check way\\app.iyi & iyi test way & iyi fmt --check way & cd way && iyi run app.iyi & iyi build app.iyi & cd .. & rmdir way"])
    r("spelled", "another drive", ["cmd", "subst Q: @ROOT@ & cd /d Q:\\ & iyi run hello.iyi & iyi run app\\app.iyi & iyi check err.iyi & iyi check -f json Q:\\err.iyi & iyi build -o p hello.iyi & iyi test app & iyi fix typo.iyi & iyi mod context app\\app.iyi & cd /d C:\\ & iyi run Q:\\app\\app.iyi & iyi check Q:\\err.iyi & iyi build -o Q:\\p2 Q:hello.iyi & Q:\\p2 & iyi fmt Q:\\ugly.iyi & iyi run Q: & subst Q: /d"])
    r("spelled", "the root of a drive is a project", ["cmd", "subst R: @ROOT@\\proj & cd /d R:\\ & iyi run . & iyi build . & iyi check . & iyi test & iyi fmt --check . & iyi mod tidy & iyi mod context src\\main.iyi & iyi clean & iyi doc --package & dir /b & cd /d C:\\ & subst R: /d"])
    r("spelled", "a cache on another drive", ["cmd", "mkdir @ROOT@\\cc & subst S: @ROOT@\\cc & set IYI_CACHE_DIR=S:\\c& iyi run hello.iyi & iyi build hello.iyi & iyi test app & iyi env IYI_CACHE_DIR & subst S: /d"])
    r("spelled", "a share", ["cmd", "set R=@ROOT@& pushd \\\\localhost\\C$ && call iyi run \\\\localhost\\C$%R:~2%\\app\\app.iyi & call iyi check \\\\localhost\\C$%R:~2%\\err.iyi & call iyi build -o \\\\localhost\\C$%R:~2%\\p \\\\localhost\\C$%R:~2%\\hello.iyi & call \\\\localhost\\C$%R:~2%\\p & call iyi fmt --check \\\\localhost\\C$%R:~2%\\ugly.iyi & call iyi test \\\\localhost\\C$%R:~2%\\app & popd"])
else:
    r("spelled", "--affected with another case", "check --affected APP/LIB.iyi", "test --affected APP/LIB.iyi", tree=WHOLE)
    each("spelled", "run app//app.iyi", "run ./app/../app/app.iyi", "run APP/APP.IYI", "run Hello.iyi", "check @ROOT@/ERR.iyi", "check APP/app.iyi", "test APP", "test app/", "test ./app/", "fmt --check APP", "fmt UGLY.iyi", "fix TYPO.iyi", "doc APP/lib.iyi", "vet TYPES.iyi", "mod context APP/app.iyi", 
         "build -o /dev/null hello.iyi", "run /dev/null", "HELLO.IYI", "tool implementations -c TYPES.iyi:14:8 types.iyi", "build -o OUT hello.iyi", ["build", "-o", "a b/c ş", "hello.iyi"], "check --exclude-warnings OLD.iyi old.iyi")
    r("spelled", "a directory entered in another case", ["$", "cd APP && { iyi run app.iyi; iyi check --affected lib.iyi; iyi test; iyi mod tidy; iyi doc lib.iyi; iyi build app.iyi; }"])
    r("spelled", "a link to a directory", ["$", "ln -s app way; iyi run way/app.iyi; iyi check way/app.iyi; iyi test way; iyi fmt --check way; cd way; iyi run app.iyi; iyi build app.iyi; cd ..; rm way"])
    r("spelled", "a letter in two parts", ["$", "D=$(printf 'c\\314\\247ay'); C=$(printf '\\303\\247ay'); mkdir $D; cp hello.iyi err.iyi $D; iyi run $C/hello.iyi; iyi check $C/err.iyi; iyi check $D/err.iyi; iyi build $C/hello.iyi -o $C/p; ls $D | od -c; rm -r $D"])

# 5. The shells, and a terminal of one's own (bench/lib/console.py).
CONSOLE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "console.py")
IYI = "iyi.exe" if WINDOWS else "iyi"
SCREEN = {"screen.iyi": 'puts "ş ğ 日本 é 🎉"\nSTDOUT.print "no end"\nSTDOUT.flush\nSTDERR.puts " err ü"\nputs STDOUT.tty?, STDIN.tty?\n',
          "asks.iyi": 'STDOUT.print "name? "\nSTDOUT.flush\nname = STDIN.read_line(true)\nputs "hi #{name}"\n'}
TERMINAL = {} if WINDOWS else {"TERM": "xterm-256color"}


def console(*line):
    return ["program", "@PYTHON@", CONSOLE, *line]
for line in ("check err.iyi", "check typo.iyi", "check syn.iyi", "check warn.iyi", "check spawn.iyi", "run crash.iyi", "run screen.iyi", "run ışık/şeker.iyi", "check ışık/yanlış.iyi", "test ışık", "test tests", "test app", "test --cached app",
             "fmt --check ugly.iyi", "fix typo.iyi", "help", "doc app/lib.iyi", "run nope.iyi", "run --no-color err.iyi", "tool hierarchy types.iyi", "vet types.iyi", "nonesuch", "build --progress hello.iyi", "mod context app/app.iyi", "doctor"):
    r("console", line, console(IYI, *line.split(" ")), tree=SCREEN, env=TERMINAL)
r("console", "a program that asks", console("--keys", "ay\\r", "--after", "name?", IYI, "run", "asks.iyi"), tree=SCREEN)
r("console", "a source typed", console("--keys", "puts 7\\r" + ("\\x1a\\r" if WINDOWS else "\\x04"), IYI, "run", "--stdin-filename", "x.iyi"))
r("console", "NO_COLOR", console(IYI, "check", "err.iyi"), env=dict(TERMINAL, NO_COLOR="1"))
r("console", "a terminal that has no colours", console(IYI, "check", "err.iyi"), env={"TERM": "dumb"})
r("shell", "a script's bytes", ["$", "iyi run args.iyi 'a b' 'c\"d' '' 'e\\' 'ü ş' '*' </dev/null; iyi run args.iyi -- --help -x '&' '|' '%PATH%' '^' </dev/null; iyi build args.iyi && ./args 'a b' 'c\"d' '' 'e\\' 'ü ş' '\\\"' </dev/null"])
if WINDOWS:
    r("shell", "cmd", ["cmd", "iyi run hello.iyi > out.txt & type out.txt & echo %ERRORLEVEL% & type hello.iyi | iyi run args.iyi & iyi run crash.iyi 2> err.txt & call echo %^ERRORLEVEL% & type err.txt & del out.txt err.txt"], ["cmd", "iyi run args.iyi \"a b\" c\\\"d \"\" \"e\\\\\" *.iyi ^& %OS% < nul"], ["cmd", "iyi fmt --check *.iyi"], ["cmd", "iyi run hello.iyi && echo yes || echo no & iyi run crash.iyi 2>nul && echo yes || echo no"], ["cmd", "iyi run ışık\\şeker.iyi ş ı & iyi check ışık\\yanlış.iyi"], ["cmd", "iyi.exe run hello.iyi 1>nul 2>&1 & iyi build -o prog args.iyi & echo in| prog x & prog x < hello.iyi"])
    PS = "[Console]::OutputEncoding = [Text.Encoding]::UTF8\n$OutputEncoding = [Text.Encoding]::UTF8\n"
    r("shell", "PowerShell", ["powershell", PS + "iyi run hello.iyi; $LASTEXITCODE; $x = iyi run hello.iyi; $x.GetType().Name; $x.Length; 'in' | iyi run args.iyi a 'b c' 'd\"e' ''; $LASTEXITCODE; iyi run crash.iyi 2>$null; $LASTEXITCODE; iyi run .\\ışık\\şeker.iyi ş ı 2>$null; Get-Content hello.iyi | iyi fmt -; iyi run hello.iyi | Out-File o.txt -Encoding utf8; Get-Content o.txt; del o.txt"],
      ["powershell", PS + "iyi check err.iyi 2>&1 | % { \"$_\" }; iyi build -o prog args.iyi; 'q' | .\\prog.exe 1; $LASTEXITCODE; iyi run args.iyi *.iyi </dev/null"], ["powershell", PS + "iyi check -f json err.iyi | ConvertFrom-Json | % { $_.message; $_.file }; iyi test --json tests | % { $_ | ConvertFrom-Json } | Out-Null; $?"])
r("shell", "streams that are closed", ["$", "iyi run hello.iyi >&-; echo $?; iyi check err.iyi 2>&-; echo $?; iyi run args.iyi <&-; echo $?; iyi version >&-; echo $?"], ["$", "iyi doc String | head -1; echo ${PIPESTATUS[0]} >/dev/null; iyi help | head -2"])
r("shell", "a pipe that is read later", ["$", "(iyi run hello.iyi; iyi check err.iyi) 2>&1 | (sleep 1; cat)"])
r("shell", "a large output", ["$", "printf 'i = 0\\nwhile i < 200000\\n  puts i\\n  i += 1\\nend\\n' > many.iyi; iyi run many.iyi | cksum; iyi run many.iyi > f; cksum < f; rm f many.iyi"])

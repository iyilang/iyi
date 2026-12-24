TREE = {
 "hello.iyi": 'puts "hi"\n',
 "args.iyi": 'puts Program.args.join("|")\nputs read_input\nexit(3)\n',
 "err.iyi": 'x = 1\nx.nope\n',
 "typo.iyi": 'x = "abc"\nputs x.sise\n',
 "syn.iyi": 'def foo\n  1 +\n',
 "crash.iyi": 'def f(n : Int32) : Int32\n  raise "boom" if n == 0\n  f(n - 1)\nend\nputs f(3)\n',
 "warn.iyi": '@[Deprecated("use new_way")]\ndef old_way : Nil\nend\nold_way\nputs "w"\n',
 "flag.iyi": '{% if flag?(:mine) %}\n  puts "mine"\n{% else %}\n  puts "not mine"\n{% end %}\n{% if flag?(:release) %}\n  puts "release"\n{% end %}\n{% if flag?(:debug) %}\n  puts "debug"\n{% end %}\n',
 "ugly.iyi": 'x   =  1\nputs( x )\n',
 "types.iyi": 'class Animal\n  @name : String = "a"\n  def name : String\n    @name\n  end\n  def unused : Int32\n    1\n  end\nend\nclass Dog < Animal\nend\nd = Dog.new\ns = "x"\nn = 1\nputs d.name\n',
 "macro.iyi": 'macro twice(e)\n  {{e}}\n  {{e}}\nend\ntwice(puts "t")\n',
 "spawn.iyi": 'x = [1, 2]\ngroup do |g|\n  g.spawn { x << 3 }\nend\nputs x.size\n',
 "spawns.iyi": 'c = Channel(Int32).new(2)\ngroup do |g|\n  g.spawn { c.send(1) }\n  g.spawn(unit: :same) { c.send(2) }\n  g.spawn(unit: :new) { c.send(3) }\nend\nputs c.receive\n',
 "spawn_new.iyi": 'x = [1, 2]\ngroup do |g|\n  g.spawn(unit: :new) { x << 3 }\nend\nputs x.size\n',
 "old.iyi": '@[Deprecated]\nclass Old\n  @[Deprecated("no")]\n  def self.make : Old\n    new\n  end\n\n  @[Deprecated("b instead")]\n  def a : Int32\n    1\n  end\nend\n\n@[Deprecated("two")]\nmacro twice(e)\n  {{e}}\n  {{e}}\nend\n\n@[Deprecated("a literal")]\nLIMIT = 3\n\nclass Kid < Old\nend\n\ndef f(x : Int32) : Int32\n  Kid.new.a + x\nend\n\nputs Old.make.a + LIMIT\nputs f(1)\nputs f(2)\ntwice(puts "t")\n',
 "using.iyi": 'module using\n\nimport app/lib\nusing app/lib::{helper}\nusing std/math\n\nputs 1\n',
 "chars.iyi": 'puts "abc".index("b")\nputs [1, 2].join(\',\')\nputs "abc".upcse\n',
 "raw.iyi": 'p = Pointer(Int32).malloc(1)\np.value = 3\nputs p.value\n',
 "vector.iyi": 'puts UInt64x2.new(1_u64)\n',
 "tally.iyi": 'module tally\n\npub class Tally\n  property n : Int32 = 0\nend\n',
 "spawn_line.iyi": 'module spawn_line\nimport tally::{Tally}\n\nt = Tally.new\ngroup do |g|\n  g.spawn do\n    t.n = 1\n  end\nend\nputs t.n\n',
 "holder.iyi": 'module holder\n\npub class Holder\n  def initialize(@p : Pointer(Int32))\n  end\nend\n',
 "held.iyi": '@[Unsafe("a pointer")]\nmodule held\nimport holder::{Holder}\n\nHolder.new(Pointer(Int32).malloc(1))\n',
 "keeps.iyi": '@[Unsafe("a pointer")]\nmodule keeps\n\npub struct Keeps(T)\n  @n : Int32 = 1\n\n  def take(x : T) : Int32\n    @n\n  end\nend\n',
 "kept.iyi": '@[Unsafe("a pointer")]\nmodule kept\nimport keeps::{Keeps}\n\nputs Keeps(Pointer(Int32)).new.take(Pointer(Int32).malloc(1))\n',
 "old_class.iyi": 'module old_class\n\n@[Deprecated("use New")]\nclass Older\n  def n : Int32\n    1\n  end\nend\n\nputs Older.new.n\n',
 "marked.iyi": '@[Unsafe("no need")]\nmodule marked\n\ndef one : Int32\n  1\nend\n\nputs one\n',
 "latin.iyi": "LATIN1",
 "empty.iyi": '',
 "bad.txt": 'puts 1\n',
 "UP.IYI": 'puts 1\n',
 "cr.cr": 'puts "other"\n',
 "adir/x.iyi": 'puts "x"\n',
 "app/iyi.mod": 'module app\n',
 "app/app.iyi": 'module app\n\nimport lib::{Greeter}\n\nputs Greeter.new("bob").greet\n',
 "app/lib.iyi": 'module lib\n\n# Greets.\npub class Greeter\n  def initialize(@name : String)\n  end\n\n  # The greeting.\n  def greet : String\n    "hello #{@name}"\n  end\nend\n\npub def helper(x : Int32) : Int32\n  x + 1\nend\n',
 "app/lib_test.iyi": 'module lib_test\n\nimport lib::{Greeter}\n\nraise "no" unless Greeter.new("a").greet == "hello a"\n',
 "tests/ok_test.iyi": 'puts "ok"\n',
 "tests/fail_test.iyi": 'puts "evidence"\nexit(2)\n',
 "tests/nobuild_test.iyi": 'x = 1\nx.nope\n',
 "brokenapp/iyi.mod": 'module broken app\n',
 "brokenapp/m.iyi": 'puts 1\n',
 "reqapp/iyi.mod": 'module reqapp\nrequire example.invalid/a/b v1.0.0\n',
 "reqapp/reqapp.iyi": 'module reqapp\nimport example.invalid/a/b\n',
 "miss.iyi": 'import nope/there\n',
 "must.iyi": 'import std/annotations::{MustUse}\n\n@[MustUse]\ndef answer : Int32\n  42\nend\n\ndef forward : Int32\n  answer\nend\n\ndef after_more : Int32\n  puts 0\n  answer\nend\nputs after_more\n\ndef dropped : Nil\n  answer\nend\n\ndef early(flag : Bool) : Nil\n  if flag\n    answer\n  else\n    puts 1\n  end\nend\n\nvalue = answer\nputs value + forward\nanswer\nputs answer\ndropped\nearly(true)\nif value > 1\n  answer\nend\ni = 0\nwhile i < 2\n  i += 1\n  answer\nend\n[1, 2].each do |x|\n  answer\n  puts x\nend\n[1].each { |x| answer }\nanswer\n',
 "must_methods.iyi": 'class Box\n  def initialize(@n : Int32)\n  end\n\n  @[MustUse]\n  def taken : Int32\n    @n\n  end\n\n  @[MustUse]\n  def self.make(n : Int32) : Box\n    Box.new(n)\n  end\n\n  def use : Nil\n    taken\n    self.taken\n  end\nend\n\ntrait Shape\n  abstract def area : Int32\nend\n\nclass Sq\nend\n\nimpl Shape for Sq\n  @[MustUse]\n  def area : Int32\n    1\n  end\nend\n\nclass Ci\nend\n\nimpl Shape for Ci\n  def area : Int32\n    2\n  end\nend\n\n@[MustUse]\n@[Deprecated("old")]\ndef both : Int32\n  3\nend\n\n@[MustUse]\ndef kind(x : T) : T forall T\n  x\nend\n\nmacro twice(e)\n  {{ e }}\n  {{ e }}\nend\n\nbox = Box.make(3)\nBox.make(4)\nbox.taken\nbox.use\nshapes = [] of Shape\nshapes << Sq.new\nshapes << Ci.new\nshapes.each do |s|\n  s.area\n  puts 1\nend\nboth\nkind(1)\nkind("a")\ntwice(box.taken)\nx = begin\n  box.taken\n  5\nend\nputs x\ncase x\nwhen 5\n  box.taken\nelse\n  puts 0\nend\nbegin\n  box.taken\nend\nbox.taken if x == 5\nunless x == 4\n  box.taken\nend\n',
 "must_macro.iyi": '@[MustUse]\ndef m : Int32\n  3\nend\nmacro twice(e)\n  {{ e }}\n  {{ e }}\nend\ntwice(m)\n',
 "must_own.iyi": '@[MustUse]\ndef m : Int32\n  3\nend\nmacro own\n  m\n  puts 1\nend\nown\nown\n',
 "must_bad.iyi": 'import std/annotations::{MustUse}\n@[MustUse(1)]\ndef answer : Int32\n  42\nend\n',
 "proj/src/main.iyi": 'puts "src"\n',
 "proj/main.iyi": 'puts "not this one"\n',
 "proj2/main.iyi": 'puts Program.args.size\n',
 "proj3/iyi.mod": 'module example.com/me/my-tool\n',
 "proj3/my_tool.iyi": 'module my_tool\n\nputs "root module"\n',
 "proj4/a.iyi": 'puts "a"\n',
 "proj4/b.iyi": 'puts "b"\n',
 "proj4/c.iyi": 'puts "c"\n',
 "proj4/sub/keep.txt": 'kept\n',
 "mods/readme.txt.keep": '',
}
del TREE["mods/readme.txt.keep"]
CASES = []
def g(group, *argvs, **kw):
    for a in argvs:
        c = {"group": group, "argv": a.split(" ") if isinstance(a, str) else a}
        if a == "": c["argv"] = []
        c.update(kw); CASES.append(c)
def r(group, *runs, **kw):
    CASES.append(dict(group=group, runs=[x.split(" ") if isinstance(x, str) else x for x in runs], **kw))
VERBS = "init get build run mod doc test vet check fmt fix bind migrate lsp mcp daemon env clear_cache tool version help".split()
g("top", "", "--help", "-h", "help", "h", "version", "--version", "-v", "version extra", "help nonesuch", "help spec", "nonesuch", "nonesuch.iyi", "nonesuch.cr", "spec", "eval 1", "repl", "play", "docs", "deps", "b hello.iyi", "t", "m", ["" ], "--nonesuch", "adir", "ext a b")
g("help", *[f"{v} --help" for v in VERBS if v not in ("version", "help")]); g("help", *[f"{v} -h" for v in VERBS if v not in ("version", "help")])
g("help", *[f"help {v}" for v in VERBS])
g("help", *[f"mod {s} --help" for s in "tidy reach release context diff dump download verify".split()]); g("help", *[f"daemon {s} --help" for s in "start stop status build".split()])
TOOLS = "bind context dependencies expand flags format hierarchy implementations macro_code_coverage types unreachable".split()
g("help", *[f"tool {t} --help" for t in TOOLS])
# build
g("build", "build", "build hello.iyi", "build -o out hello.iyi", "build -o adir hello.iyi", "build -o adir/ hello.iyi", "build -o nodir/x hello.iyi", "build -o hello.iyi hello.iyi", ["build", "-o", "", "hello.iyi"], "build nope.iyi", "build adir", ["build", ""], "build bad.txt", "build UP.IYI", "build cr.cr", "build err.iyi", "build syn.iyi", "build typo.iyi", "build miss.iyi", "build empty.iyi", "build --nonesuch hello.iyi", "build -o", "build hello.iyi adir/x.iyi", "build --prelude empty empty.iyi")
g("build flags", "build --release hello.iyi", *[f"build -O {l} hello.iyi" for l in "0123sz"], "build -O9 hello.iyi", "build -Dmine flag.iyi", "build --debug hello.iyi", "build --no-debug hello.iyi", "build --static hello.iyi", "build --single-module hello.iyi", "build --threads 2 hello.iyi", "build --threads 0 hello.iyi", "build --threads x hello.iyi", "build --stats hello.iyi", "build --progress hello.iyi", "build --time hello.iyi", "build --verbose hello.iyi", "build --no-codegen hello.iyi", "build --no-codegen err.iyi", "build --error-trace err.iyi", "build --no-color err.iyi", "build -f json err.iyi", "build -f json hello.iyi", "build -f json nope.iyi", "build -f xml hello.iyi", "build --emit asm hello.iyi", "build --emit obj hello.iyi", "build --emit llvm-ir hello.iyi", "build --emit llvm-bc hello.iyi", "build --emit zzz hello.iyi", "build --cross-compile hello.iyi", "build --cross-compile --target aarch64-apple-darwin hello.iyi", "build --target x86_64-unknown-linux-gnu hello.iyi", "build --target zz hello.iyi", "build --mcpu native hello.iyi", "build --mcpu nonesuch hello.iyi", "build --mattr +avx2 hello.iyi", "build --mcmodel small hello.iyi", "build --mcmodel zz hello.iyi", "build --frame-pointers always hello.iyi", "build --frame-pointers zz hello.iyi", "build --x86-asm-syntax intel hello.iyi", "build --link-flags -s hello.iyi", "build --ll hello.iyi", "build --warnings all warn.iyi", "build --warnings none warn.iyi", "build --warnings zz warn.iyi", "build --error-on-warnings warn.iyi", "build --error-on-warnings hello.iyi", "build --exclude-warnings warn.iyi warn.iyi", "build --explain-spawn spawn.iyi", "build --explain-spawn-std hello.iyi", "build --iyi-keep App hello.iyi", "build --emit-iyimod mods -o a.out app/app.iyi", "build --use-iyimod nodir -o a.out app/app.iyi", "build --use-iyimod adir -o a.out app/app.iyi", "build --use-iyimod hello.iyi -o a.out app/app.iyi", "build --crystal cr.cr", "build --prelude nope hello.iyi", ["build", "--prelude", "", "hello.iyi"], "build --force hello.iyi", "build --emit-bind adir hello.iyi")
g("build flags", "build --stdin-filename s.iyi", stdin='puts "in"\n'); g("build flags", "run --stdin-filename s.iyi", stdin='puts "in"\n'); g("build flags", "check --stdin-filename s.iyi", stdin='x = 1\nx.nope\n'); g("build flags", "build -", "run -", stdin='puts "in"\n')
r("build", "build hello.iyi", "build hello.iyi", "build --force hello.iyi", "build --stats hello.iyi", name="build twice, --force, --stats")
# run
g("run", "run", "run hello.iyi", "hello.iyi", "run args.iyi a b", "run args.iyi -- a b", "args.iyi a b", "args.iyi -- a -b", "run crash.iyi", "run --release hello.iyi", "run -Dmine flag.iyi", "flag.iyi -Dmine", "-Dmine flag.iyi", "run --release flag.iyi", "run -d flag.iyi", "run nope.iyi", "run err.iyi", "run syn.iyi", "run -o prog hello.iyi", "run --no-codegen hello.iyi", "run --time hello.iyi", "run --stats hello.iyi", "run warn.iyi", "run --error-on-warnings warn.iyi", "run --sandbox hello.iyi", "run --emit obj hello.iyi", "run --nonesuch hello.iyi", "run cr.cr", "run spawn.iyi", stdin="line\n")
g("run", "run app.iyi", "run ./app.iyi", "run ../hello.iyi", "check app.iyi", "build app.iyi", "test", "run lib.iyi", "vet app.iyi", cwd="app"); g("run", "run app/app.iyi", "run @ROOT@/app/app.iyi", "check app/app.iyi")
g("run", "run m.iyi", "check m.iyi", cwd="brokenapp"); g("run", "run reqapp.iyi", "check reqapp.iyi", "mod tidy", "mod reach", cwd="reqapp", env={"http_proxy": "http://127.0.0.1:1", "https_proxy": "http://127.0.0.1:1"})
# check
g("check", "check", "check hello.iyi", "check err.iyi", "check syn.iyi", "check typo.iyi", "check miss.iyi", "check nope.iyi", "check adir", "check warn.iyi", "check --error-on-warnings warn.iyi", "check --warnings none warn.iyi", "check -f json hello.iyi", "check -f json err.iyi", "check -f json syn.iyi", "check -f json typo.iyi", "check -f json warn.iyi", "check -f json nope.iyi", "check -f json miss.iyi", "check spawn.iyi", "check -f json spawn.iyi", "check --explain-spawn spawn.iyi", "check -Dmine flag.iyi", "check --release hello.iyi", "check --error-trace err.iyi", "check empty.iyi", "check cr.cr", "check hello.iyi err.iyi", "check --affected", "check --affected lib.iyi x", "check --affected adir", "check -s hello.iyi", "check -t hello.iyi", "check -f zz hello.iyi")
g("check", "check --affected lib.iyi", "check --affected app.iyi", "check --affected nope.iyi", "check --affected lib.iyi --json", "check --affected gone.iyi", "check --affected iyi.mod", cwd="app")
# test
g("test", "test tests/ok_test.iyi", "test tests", "test app", "test adir", "test nope", "test hello.iyi", "test --json tests", "test --json app", "test --timeout 5 tests/ok_test.iyi", "test --timeout x", "test --affected app/lib.iyi", "test --affected nope.iyi", "test --release app", "test -Dmine app", "test --chaos=1 app", "test --chaos-runs 2 app", "test --cached app", "test --fresh app", "test --explain app", "test --shard 1/2 tests", "test --shard 3/2 tests", "test --shard zz tests", "test --import-index a=b", "test --export-index a=b", "test --list-imports", "test --clear-imports", "test -p app", "test -v app", "test --run zz app", "test --nonesuch", "test tests/ok_test.iyi --json", ["test", ""])
# tool
g("tool", "tool", "tool nonesuch", "tool f", "tool flags", "tool flags adir", "tool flags flag.iyi", "tool flags cr.cr", "tool flags nope", "tool hierarchy types.iyi", "tool hierarchy -e Animal types.iyi", "tool hierarchy -f json -e Dog types.iyi", "tool hierarchy", "tool types types.iyi", "tool types", "tool types err.iyi", "tool dependencies app/app.iyi", "tool dependencies -f flat app/app.iyi", "tool dependencies -f dot app/app.iyi", "tool dependencies -f mermaid app/app.iyi", "tool dependencies --verbose app/app.iyi", "tool dependencies hello.iyi", "tool dependencies -f zz hello.iyi", "tool context -c types.iyi:15:1 types.iyi", "tool context types.iyi", "tool context -c zz types.iyi", "tool context -f json -c types.iyi:7:5 types.iyi", "tool expand -c macro.iyi:5:1 macro.iyi", "tool expand -f json -c macro.iyi:5:1 macro.iyi", "tool expand -c macro.iyi:1:1 macro.iyi", "tool implementations -c types.iyi:15:8 types.iyi", "tool implementations -f json -c types.iyi:15:8 types.iyi", "tool implementations -c types.iyi:1:1 types.iyi", "tool unreachable types.iyi", "tool unreachable -f json types.iyi", "tool unreachable -f csv types.iyi", "tool unreachable --tallies types.iyi", "tool unreachable --check types.iyi", "tool unreachable -f codecov types.iyi", "tool unreachable hello.iyi", "tool macro_code_coverage macro.iyi", "tool bind hello.iyi")
g("vet", "vet", "vet types.iyi", "vet hello.iyi", "vet -f json types.iyi", "vet err.iyi", "vet nope.iyi", "vet --tallies types.iyi", "vet app/app.iyi")
g("fmt", "fmt ugly.iyi", "format ugly.iyi", "tool format ugly.iyi", "fmt --check ugly.iyi", "fmt --check hello.iyi", "fmt nope.iyi", "fmt syn.iyi", "fmt adir", "fmt -e adir", "fmt --nonesuch", "fmt cr.cr", "fmt UP.IYI"); g("fmt", "fmt -", "fmt - --stdin-filename a.iyi", "fmt --check -", stdin="x   = 1\n"); g("fmt", "fmt", "fmt --check", cwd="app")
g("fix", "fix", "fix typo.iyi", "fix --json typo.iyi", "fix err.iyi", "fix hello.iyi", "fix nope.iyi", "fix adir", "fix syn.iyi", "fix a b", "fix --nonesuch")
g("doc", "doc", "doc app/lib.iyi", "doc --json app/lib.iyi", "doc String", "doc --json String", "doc Nonesuch", "doc nope.iyi", "doc hello.iyi", "doc std/file", "doc adir", "doc a b", "doc --package", "doc --nonesuch", "doc Int32"); g("doc", "doc --package", "doc lib.iyi", "doc lib", cwd="app")
g("mod", "mod", "mod nonesuch", "mod tidy", "mod tidy x", "mod tidy --check", "mod reach", "mod reach x", "mod release", "mod release 1.0", "mod release v0.1.0", "mod verify", "mod verify x", "mod download", "mod download zz", "mod dump", "mod dump nope", "mod dump hello.iyi", "mod dump adir", "mod diff", "mod diff a b", "mod diff hello.iyi hello.iyi", "mod context", "mod context hello.iyi", "mod context app/app.iyi", "mod context --json app/app.iyi", "mod context app/lib.iyi", "mod context nope.iyi")
g("mod", "mod tidy", "mod tidy --check", "mod reach", "mod release", "mod release v0.1.0", "mod verify", cwd="app"); g("mod", "mod tidy", "mod reach", "mod verify", cwd="brokenapp")
r("mod", "build --emit-iyimod mods -o a.out app.iyi", "mod dump mods/lib.iyimod", "mod dump --declarations mods/lib.iyimod", "mod dump --json mods/lib.iyimod", "mod diff mods/lib.iyimod mods/lib.iyimod", "mod diff --exit-code mods/lib.iyimod mods/lib.iyimod", "build --use-iyimod mods -o b.out app.iyi", cwd="app", name="emit, dump, diff and use an artifact")
g("get", "get", "get nope", "get --check", "get -u", "get example.invalid/a/b", "get example.invalid/a/b@v1.0.0", "get --nonesuch"); g("get", "get --check", "get -u", "get example.invalid/a/b@v1.0.0", "get zz", cwd="app", env={"http_proxy": "http://127.0.0.1:1", "https_proxy": "http://127.0.0.1:1"})
g("init", "init hello2", "init example.com/me/new-app", "init example.com/me/new-app sub", "init hello2 adir", "init hello", "init .", "init", "init class", "init string", "init Foo", "init a b c", "init --force", "init a.b/c/v2 d", ["init", ""], "init x hello.iyi", "init app/v2", ["init", "app2", "a b"], ["init", "app2", "a$b"], ["init", "app2", "it's"]); g("init", "init", cwd="adir"); g("init", "init", cwd="app"); r("init", "init kem k", ["$", "cd k && iyi run kem.iyi && iyi test && iyi check kem.iyi && iyi fmt --check"], name="init then run, test, check, fmt")
g("env", "env", "env IYI_PATH", "env IYI_PATH IYI_CACHE_DIR", "env NOPE", "env -- IYI_PATH", "env CRYSTAL_VERSION", "env --nonesuch", "env IYI_PATH IYI_NOPE"); g("env", "env", env={"IYI_OPTS": "--release -Dx y", "IYI_PATH": "a:b", "IYI_PRIVATE": "z", "IYI_PROXY": "p q", "IYI_LIBRARY_PATH": "$ORIGIN/x"}); g("env", "env", env={"CRYSTAL_OPTS": "--release", "CRYSTAL_PATH": "/a:/b", "CRYSTAL_EXEC_PATH": "/x", "IYI_NOPROXY": "", "IYI_SUMDB": ""})
g("clear_cache", "clear_cache", "clear_cache -v", "clear_cache x", "clear_cache --nonesuch", env={"IYI_CACHE_DIR": "@ROOT@/cc/dd"}); r("clear_cache", "build hello.iyi", "clear_cache -v", ["$", "ls cc; true"], "build hello.iyi", env={"IYI_CACHE_DIR": "@ROOT@/cc"}, name="clear_cache after a build")
g("bind", "bind", "bind --mods", "bind --lib nodir", "bind x"); g("migrate", "migrate", "migrate nodir", "migrate adir", "migrate --check adir", "migrate --nonesuch"); g("daemon", "daemon", "daemon status", "daemon stop", "daemon nonesuch", "daemon build hello.iyi")
g("lsp", "lsp x"); INIT = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'; g("lsp", "lsp", stdin=f"Content-Length: {len(INIT)}\r\n\r\n{INIT}", timeout=20); g("mcp", "mcp x"); g("mcp", "mcp", stdin='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{}}}\n{"jsonrpc":"2.0","id":2,"method":"tools/list"}\n', timeout=20)
# environment
for e in ({"IYI_OPTS": "--release"}, {"CRYSTAL_OPTS": "-Dmine"}, {"IYI_OPTS": "-Dmine"}, {"IYI_OPTS": "--nonesuch"}, {"IYI_OPTS": ""}): g("env vars", "run flag.iyi", "check flag.iyi", env=e)
g("env vars", "run hello.iyi", env={"IYI_PATH": "nowhere"}); g("env vars", "run hello.iyi", env={"IYI_PATH": "@INST@/share/iyi/src"}); g("env vars", "run hello.iyi", "check hello.iyi", env={"IYI_CACHE_DIR": "@ROOT@/hello.iyi"}); g("env vars", "run hello.iyi", env={"IYI_CACHE_DIR": ""}); g("env vars", "run hello.iyi", env={"IYI_CACHE_DIR": "@ROOT@/new/cache"}); g("env vars", "run hello.iyi", env={"TMPDIR": "/nonexistent"}); g("env vars", "build hello.iyi", env={"IYI_DISABLE_BUILD_RECORD": "1"}); g("env vars", "build hello.iyi", "tool format --help", "check err.iyi", env={"NO_COLOR": "1"}); g("env vars", "check err.iyi", env={"FORCE_COLOR": "1"}); g("env vars", "run hello.iyi", env={"PATH": "/nonexistent"})

MIRROR = r"""set -e
export GIT_AUTHOR_DATE='2026-01-02T03:04:05Z' GIT_COMMITTER_DATE='2026-01-02T03:04:05Z' GIT_CONFIG_GLOBAL=/dev/null
mk() { mkdir -p "$1"; cd "$1"; git init -q -b main .; }
ci() { git add -A; git -c user.name=a -c user.email=a@b commit -q -m "$1"; [ -z "$2" ] || git tag "$2"; }
R=$PWD
mk mirror/example.com/me/liba; printf 'module example.com/me/liba
' > iyi.mod; printf 'module liba

pub def greeting : String
  "a1"
end
' > liba.iyi; ci one v0.1.0
printf 'module liba

import std/file

pub def greeting : String
  "a2"
end
' > liba.iyi; ci two v0.2.0; printf '# later
' >> liba.iyi; ci three ''
cd "$R"; mk mirror/example.com/me/libb; printf 'module example.com/me/libb
require example.com/me/liba v0.1.0
' > iyi.mod; printf 'module libb

import example.com/me/liba::{greeting}

pub def twice : String
  greeting + greeting
end
' > libb.iyi; ci one v1.0.0
cd "$R"; mk mirror/example.com/me/untagged; printf 'module example.com/me/untagged
' > iyi.mod; printf 'module untagged
' > untagged.iyi; ci one ''
mkdir -p "$R/user"; cd "$R/user"; printf 'module user
' > iyi.mod; printf 'module user

import example.com/me/libb::{twice}

puts twice
' > user.iyi
"""
M = dict(env={"IYI_MOD_MIRROR": "@ROOT@/mirror", "IYI_CACHE_DIR": "@ROOT@/cache"})
def m(name, *cmds): r("packages", ["$", MIRROR], *[["$", "cd user && " + c] for c in cmds], name=name, **M)
m("get, build, reach, verify", "iyi get example.com/me/libb", "cat iyi.mod iyi.sum", "iyi run user.iyi", "iyi mod reach", "iyi mod verify", "iyi mod tidy", "iyi mod tidy --check", "iyi get -u --check", "iyi get -u")
m("tidy adds and removes", "iyi mod tidy --check", "iyi mod tidy", "cat iyi.mod", "printf 'module user\nputs 1\n' > user.iyi; iyi mod tidy", "cat iyi.mod iyi.sum")
m("get versions", "iyi get example.com/me/liba@v0.1.0 --as a", "iyi get example.com/me/liba", "cat iyi.mod", "iyi get example.com/me/liba@v0.1.0", "iyi get example.com/me/liba@v9.0.0", "iyi get example.com/me/liba@main", "iyi get example.com/me/untagged", "iyi get example.com/me/nope", "iyi get user", "iyi get example.com/me/liba@1.2.3", "iyi get example.com/me/liba@v1.2", "iyi get example.com/me/liba@-x", "iyi get example.com/me/liba@", "iyi get 'bad path'", "cat iyi.mod iyi.sum")
m("mod download from a mirror", "iyi mod download example.com/me/libb@v1.0.0", "iyi mod download -json example.com/me/libb@v1.0.0", "cd ../cache/mod/cache/download && find . -type f | grep -v info | sort | xargs sha256sum", "iyi mod verify")
m("damaged cache", "iyi get example.com/me/liba@v0.1.0", "echo x >> ../cache/mod/example.com/me/liba@v0.1.0/liba.iyi; iyi mod verify", "iyi mod tidy", "iyi run user.iyi")
g("check", "check spawns.iyi", "check --explain-spawn spawns.iyi", "check --explain-spawn-std spawns.iyi", "check spawn_new.iyi", "check old.iyi", "check -f json old.iyi", "check -f json --explain-spawn spawns.iyi", "check --exclude-warnings adir old.iyi")
g("build flags", "build --explain-spawn spawns.iyi", "build spawn_new.iyi")
g("check", "check raw.iyi", "check -f json raw.iyi", "check marked.iyi", "check -f json marked.iyi", "check using.iyi", "check -f json using.iyi", "check -f json chars.iyi", "check latin.iyi", "run latin.iyi")
g("check", "check spawn_line.iyi", "check held.iyi", "check -f json held.iyi", "check kept.iyi", "check old_class.iyi", "check vector.iyi")
g("fix", "fix using.iyi", "fix chars.iyi", "fix --json chars.iyi", "fix raw.iyi", "fix marked.iyi", "fix --json marked.iyi", "fix spawn_new.iyi", "fix latin.iyi", "fix app", "fix old.iyi", "fix --json app/app.iyi", ["fix", ""])
# A project's entry file, clean, doctor, the module graph and results that must be used.
g("project", "run .", "build .", "run . -- a b", "check .", "run --sandbox", cwd="proj"); g("project", "run . -- a b", "run --release .", cwd="proj2"); g("project", "run .", "build .", cwd="proj3")
g("project", "run .", "build .", "run --sandbox .", cwd="adir"); g("project", "run .", "build .", cwd="brokenapp"); g("project", ".", "run hello.iyi .", "clean", "clean --dry-run", "clean -h", "clean --nonesuch", "clean x", "clean --dry-run --help", "doctor --help", "doctor x", "doctor")
g("help", "help clean", "help doctor", "clean --help", "mod graph --help", "mod why --help")
r("clean", ["$", "iyi build a.iyi && iyi build b.iyi -o sub/b && iyi build c.iyi && iyi build a.iyi -o ../outside && iyi build b.iyi -o moved && mv moved away && ln -s away moved"], ["$", "echo x >> c; iyi clean --dry-run | sort"], ["$", "cd sub && iyi clean"], ["$", "iyi clean | sort; ls | grep -v dwarf"], ["$", "iyi clean; ls sub; iyi build a.iyi"], cwd="proj4", name="clean removes what was built here")
g("mod", "mod graph", "mod graph x", "mod why", "mod why a b", "mod why example.com/a", ["mod", "why", "x y"]); g("mod", "mod graph", "mod why example.com/a", cwd="app"); g("mod", "mod graph", "mod why example.com/a", cwd="brokenapp")
m("graph and why", "iyi mod graph", "iyi get example.com/me/libb", "iyi mod graph", "iyi mod why example.com/me/liba", "iyi get example.com/me/liba", "iyi mod graph", "iyi mod why example.com/me/liba", "iyi mod why example.com/me/libb", "iyi mod why user", "iyi mod why example.com/me/nope", "cat iyi.mod iyi.sum")
g("must use", "check must.iyi", "check --error-on-warnings must.iyi", "check -f json must.iyi", "check --warnings none must.iyi", "check must_methods.iyi", "check -f json must_methods.iyi", "check must_macro.iyi", "check must_bad.iyi", "build must.iyi")
r("must use", ["$", "iyi check must_own.iyi 2>&1 | grep -c 'must be used'"], name="each expansion of a macro is told")

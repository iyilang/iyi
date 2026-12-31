TREE = {
 "hello.iyi": 'puts "hi"\n',
 "args.iyi": 'puts Program.args.join("|")\nputs read_input\nexit(3)\n',
 "err.iyi": 'x = 1\nx.nope\n',
 "typo.iyi": 'x = "abc"\nputs x.sise\n',
 "çay.iyi": 'ç = 1\nputs pointerof(ç).value\n',
 "ışık/şeker.iyi": 'def aç(ş : Int32) : String\n  "ığ"; raise "şok #{ş}" if ş > 1\n  "ö"\nend\nputs aç(1), Program.args.join("·")\nputs aç(2)\n',
 "ışık/ğ_test.iyi": 'puts "ş"\nexit(1)\n',
 "ışık/yanlış.iyi": 'şeker = 1\n"ığ"; puts şekar\n',
 "syn.iyi": 'def foo\n  1 +\n',
 "crash.iyi": 'def f(n : Int32) : Int32\n  raise "boom" if n == 0\n  f(n - 1)\nend\nputs f(3)\n',
 "fault.iyi": '@[Unsafe("reads an address that is not there")]\nmodule fault\nimport raw_part::{first}\n\nputs first\nputs Pointer(Int32).new(8_u64).value\n',
 # Ends by the signal it is given, or with the exit code; Windows has the codes alone.
 "ends.iyi": 'import std/process::{Process}\n\nif signal = Program.args[1]?\n  Process.run("kill", ["-#{signal}", Process.pid.to_s])\nend\nexit(Program.args[0].to_i)\n',
 "wide.iyi": 'import std/int\n\nn = 7_i128\n30.times { n *= 11_i128 }\nputs n // 3_i128\n',
 "warn.iyi": '@[Deprecated("use new_way")]\ndef old_way : Nil\nend\nold_way\nputs "w"\n',
 "flag.iyi": '{% if flag?(:mine) %}\n  puts "mine"\n{% else %}\n  puts "not mine"\n{% end %}\n{% if flag?(:release) %}\n  puts "release"\n{% end %}\n{% if flag?(:debug) %}\n  puts "debug"\n{% end %}\n',
 "ugly.iyi": 'x   =  1\nputs( x )\n',
 "types.iyi": 'class Animal\n  @name : String = "a"\n  def name : String\n    @name\n  end\n  def unused : Int32\n    1\n  end\nend\nclass Dog < Animal\nend\nd = Dog.new\ns = "x"\nn = 1\nputs d.name\n',
 # Defs reached through a proc literal and a `->`, a C struct's fields, and the `new` of a class nothing makes.
 "reach.iyi": '@[Unsafe("a struct of C")]\nmodule reach\n\nlib LibC\n  struct Pair\n    left : Int32\n    right : Int32\n    spare : Int32\n  end\nend\n\ndef in_literal : Nil\nend\n\ndef in_literal_of_literal : Nil\nend\n\ndef by_pointer(x : Int32) : Nil\nend\n\ndef in_uncalled_literal : Nil\nend\n\ndef unused : Nil\nend\n\nclass Panel\n  getter go : Int32 -> Nil\n\n  def initialize : Nil\n    @go = ->(col : Int32) { in_lambda(col); nil }\n  end\n\n  def in_lambda(col : Int32) : Nil\n    puts col\n  end\n\n  def by_method_pointer : Nil\n  end\nend\n\nclass Never\n  def initialize(@x : Int32)\n  end\n\n  def x : Int32\n    @x\n  end\nend\n\ndef main : Nil\n  f = ->{ in_literal }\n  f.call\n  ->{ ->{ in_literal_of_literal }.call }.call\n  p = ->by_pointer(Int32)\n  p.call(1)\n  ->{ in_uncalled_literal }\n  panel = Panel.new\n  panel.go.call(7)\n  m = ->panel.by_method_pointer\n  m.call\n  pair = LibC::Pair.new\n  pair.left = 1\n  puts pair.left + pair.right\nend\n\nmain\n',
 "macro.iyi": 'macro twice(e)\n  {{e}}\n  {{e}}\nend\ntwice(puts "t")\n',
 "spawn.iyi": 'x = [1, 2]\ngroup do |g|\n  g.spawn { x << 3 }\nend\nputs x.size\n',
 "spawns.iyi": 'c = Channel(Int32).new(2)\ngroup do |g|\n  g.spawn { c.send(1) }\n  g.spawn(unit: :same) { c.send(2) }\n  g.spawn(unit: :new) { c.send(3) }\nend\nputs c.receive\n',
 "spawn_new.iyi": 'x = [1, 2]\ngroup do |g|\n  g.spawn(unit: :new) { x << 3 }\nend\nputs x.size\n',
 "old.iyi": '@[Deprecated]\nclass Old\n  @[Deprecated("no")]\n  def self.make : Old\n    new\n  end\n\n  @[Deprecated("b instead")]\n  def a : Int32\n    1\n  end\nend\n\n@[Deprecated("two")]\nmacro twice(e)\n  {{e}}\n  {{e}}\nend\n\n@[Deprecated("a literal")]\nLIMIT = 3\n\nclass Kid < Old\nend\n\ndef f(x : Int32) : Int32\n  Kid.new.a + x\nend\n\nputs Old.make.a + LIMIT\nputs f(1)\nputs f(2)\ntwice(puts "t")\n',
 "using.iyi": 'module using\n\nimport app/lib\nusing app/lib::{helper}\nusing std/math\n\nputs 1\n',
 "named.iyi": 'def greet(name : String, times : Int32 = 1) : String\n  name * times\nend\n\nputs greet("a", timse: 3)\n',
 "noted.iyi": 'macro pick(x)\n  {% raise "Did you mean \'other\'?" %}\nend\n\npick(1)\n',
 "renamed.iyi": '@[Deprecated("Did you mean \'size\'?")]\ndef width : Int32\n  1\nend\n\ndef size : Int32\n  2\nend\n\nputs width\n',
 "bounds.iyi": 'def one(x : T) : T forall U where T : Comparable\n  x\nend\n\nputs one(1)\n',
 "offers.iyi": '\ufeffputs "ı😀", [3, 1].sort.first\r\n\tputs "ğ".index("ğ"), "ş😀".upcse\r\nputs "ç", Strin\r\n',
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
 "spawn_macro.iyi": '{% if true %}\n  x = [1]\n  group do |g|\n    g.spawn do\n      x << 2\n    end\n    g.spawn { puts 1 }\n    g.spawn(unit: :new) { puts 2 }\n  end\n{% end %}\n',
 "spawn_old.iyi": 'group do |g|\n  g.spawn_parallel { puts 1 }\n  g.spawn(serial: true) { puts 2 }\nend\n',
 "raw_part.iyi": '@[Unsafe("an address")]\nmodule raw_part\n\npub def first : Int32\n  p = Pointer(Int32).malloc(1)\n  p.value\nend\n',
 "spawn_deep.iyi": 'def far(items : Array(Int32)) : Nil\n  group do |g|\n    g.spawn { items << 3 }\n    nil\n  end\n  nil\nend\n\ndef near(items : Array(Int32)) : Nil\n  far(items)\nend\n\nlist = [1, 2]\nnear(list)\nputs list.size\n',
 "spawn_raw.iyi": 'module spawn_raw\nimport raw_part::{first}\n\ngroup do |g|\n  g.spawn { puts first }\n  g.spawn(unit: :same) { puts first }\nend\n',
 "marked.iyi": '@[Unsafe("no need")]\nmodule marked\n\ndef one : Int32\n  1\nend\n\nputs one\n',
 "latin.iyi": "LATIN1",
 "empty.iyi": '',
 "bad.txt": 'puts 1\n',
 "UP.IYI": 'puts 1\n',
 "cr.cr": 'puts "other"\n',
 "adir/x.iyi": 'puts "x"\n',
 "app/iyi.mod": 'module app\n',
 "app/app.iyi": 'module app\n\nimport lib::{Greeter}\n\nputs Greeter.new("bob").greet\n',
# A build's artifact keeps the order a type's methods are declared in and hosted's sorts them by name: declared by name.
 "app/lib.iyi": 'module lib\n\n# Greets.\npub class Greeter\n  # The greeting.\n  def greet : String\n    "hello #{@name}"\n  end\n\n  def initialize(@name : String)\n  end\nend\n\npub def helper(x : Int32) : Int32\n  x + 1\nend\n',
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
VERBS = "init get build run mod doc guide test vet check fmt fix lsp mcp env clear_cache tool version help".split()
g("top", "", "--help", "-h", "help", "h", "version", "--version", "-v", "version extra", "help nonesuch", "help spec", "nonesuch", "nonesuch.iyi", "nonesuch.cr", "spec", "eval 1", "repl", "play", "docs", "deps", "b hello.iyi", "t", "m", ["" ], "--nonesuch", "adir", "ext a b")
g("help", *[f"{v} --help" for v in VERBS if v not in ("version", "help")]); g("help", *[f"{v} -h" for v in VERBS if v not in ("version", "help")])
g("help", *[f"help {v}" for v in VERBS])
g("help", *[f"mod {s} --help" for s in "tidy reach release context diff dump download verify".split()])
TOOLS = "context dependencies expand flags format hierarchy implementations macro_code_coverage types unreachable".split()
g("help", *[f"tool {t} --help" for t in TOOLS])
# build
g("build", "build", "build hello.iyi", "build -o out hello.iyi", "build -o adir hello.iyi", "build -o adir/ hello.iyi", "build -o nodir/x hello.iyi", "build -o hello.iyi hello.iyi", ["build", "-o", "", "hello.iyi"], "build nope.iyi", "build adir", ["build", ""], "build bad.txt", "build UP.IYI", "build cr.cr", "build err.iyi", "build syn.iyi", "build typo.iyi", "build miss.iyi", "build empty.iyi", "build --nonesuch hello.iyi", "build -o", "build hello.iyi adir/x.iyi", "build --prelude empty empty.iyi")
g("build flags", "build --release hello.iyi", *[f"build -O {l} hello.iyi" for l in "0123sz"], "build -O9 hello.iyi", "build -Dmine flag.iyi", "build --debug hello.iyi", "build --no-debug hello.iyi", "build --static hello.iyi", "build --single-module hello.iyi", "build --threads 2 hello.iyi", "build --threads 0 hello.iyi", "build --threads x hello.iyi", "build --stats hello.iyi", "build --progress hello.iyi", "build --time hello.iyi", "build --verbose hello.iyi", "build --no-codegen hello.iyi", "build --no-codegen err.iyi", "build --error-trace err.iyi", "build --no-color err.iyi", "build -f json err.iyi", "build -f json hello.iyi", "build -f json nope.iyi", "build -f xml hello.iyi", "build --emit asm hello.iyi", "build --emit obj hello.iyi", "build --emit llvm-ir hello.iyi", "build --emit llvm-bc hello.iyi", "build --emit zzz hello.iyi", "build --cross-compile hello.iyi", "build --cross-compile --target aarch64-apple-darwin hello.iyi", "build --target x86_64-unknown-linux-gnu hello.iyi", "build --target zz hello.iyi", "build --mcpu native hello.iyi", "build --mcpu nonesuch hello.iyi", "build --mattr +avx2 hello.iyi", "build --mcmodel small hello.iyi", "build --mcmodel zz hello.iyi", "build --frame-pointers always hello.iyi", "build --frame-pointers zz hello.iyi", "build --x86-asm-syntax intel hello.iyi", "build --link-flags -s hello.iyi", "build --ll hello.iyi", "build --warnings all warn.iyi", "build --warnings none warn.iyi", "build --warnings zz warn.iyi", "build --error-on-warnings warn.iyi", "build --error-on-warnings hello.iyi", "build --exclude-warnings warn.iyi warn.iyi", "build --explain-spawn spawn.iyi", "build --explain-spawn-std hello.iyi", "build --iyi-keep App hello.iyi", "build -Dgc_none hello.iyi", "run -Dgc_boehm hello.iyi", "build -Dheap_partitions hello.iyi", "build --emit-iyimod mods -o a.out app/app.iyi", "build --use-iyimod nodir -o a.out app/app.iyi", "build --use-iyimod adir -o a.out app/app.iyi", "build --use-iyimod hello.iyi -o a.out app/app.iyi", "build --crystal cr.cr", "build --prelude nope hello.iyi", ["build", "--prelude", "", "hello.iyi"], "build --force hello.iyi", "build --emit-bind adir hello.iyi")
g("build flags", "build --stdin-filename s.iyi", stdin='puts "in"\n'); g("build flags", "run --stdin-filename s.iyi", stdin='puts "in"\n'); g("build flags", "check --stdin-filename s.iyi", stdin='x = 1\nx.nope\n'); g("build flags", "run --stdin-filename s.cr", "check --stdin-filename s.cr", stdin='puts "in"\n'); g("build flags", "build -", "run -", stdin='puts "in"\n')
r("build", "build hello.iyi", "build hello.iyi", "build --force hello.iyi", "build --stats hello.iyi", name="build twice, --force, --stats")
# run
g("run", "run", "run hello.iyi", "hello.iyi", "run args.iyi a b", "run args.iyi -- a b", "args.iyi a b", "args.iyi -- a -b", "run crash.iyi", "run --release hello.iyi", "run -Dmine flag.iyi", "flag.iyi -Dmine", "-Dmine flag.iyi", "run --release flag.iyi", "run -d flag.iyi", "run nope.iyi", "run err.iyi", "run syn.iyi", "run -o prog hello.iyi", "run --no-codegen hello.iyi", "run --time hello.iyi", "run --stats hello.iyi", "run warn.iyi", "run --error-on-warnings warn.iyi", "run --sandbox hello.iyi", "run --emit obj hello.iyi", "run --nonesuch hello.iyi", "run cr.cr", "run spawn.iyi", stdin="line\n")
g("run", "run fault.iyi", "run ends.iyi -- 0 KILL", "run ends.iyi -- 0 USR1", "run ends.iyi -- 0 INT", "run ends.iyi -- -1", "run ends.iyi -- -1073741819", "run ends.iyi -- -1073740940", "run ends.iyi -- -536870911")
g("run", "run app.iyi", "run ./app.iyi", "run ../hello.iyi", "check app.iyi", "build app.iyi", "test", "run lib.iyi", "vet app.iyi", cwd="app"); g("run", "run app/app.iyi", "run @ROOT@/app/app.iyi", "check app/app.iyi")
g("run", "run m.iyi", "check m.iyi", cwd="brokenapp"); g("run", "run reqapp.iyi", "check reqapp.iyi", "mod tidy", "mod reach", cwd="reqapp", env={"http_proxy": "http://127.0.0.1:1", "https_proxy": "http://127.0.0.1:1"})
# check
g("check", "check", "check hello.iyi", "check err.iyi", "check syn.iyi", "check typo.iyi", "check miss.iyi", "check nope.iyi", "check adir", "check warn.iyi", "check --error-on-warnings warn.iyi", "check --warnings none warn.iyi", "check -f json hello.iyi", "check -f json err.iyi", "check -f json syn.iyi", "check -f json typo.iyi", "check -f json warn.iyi", "check -f json nope.iyi", "check -f json miss.iyi", "check spawn.iyi", "check -f json spawn.iyi", "check --explain-spawn spawn.iyi", "check -Dmine flag.iyi", "check --release hello.iyi", "check --error-trace err.iyi", "check empty.iyi", "check cr.cr", "check hello.iyi err.iyi", "check --affected", "check --affected lib.iyi x", "check --affected adir", "check -s hello.iyi", "check -t hello.iyi", "check -f zz hello.iyi")
g("check", "check --affected lib.iyi", "check --affected app.iyi", "check --affected nope.iyi", "check --affected lib.iyi --json", "check --affected gone.iyi", "check --affected iyi.mod", cwd="app")
# test
g("test", "test tests/ok_test.iyi", "test tests", "test app", "test adir", "test nope", "test hello.iyi", "test --json tests", "test --json app", "test --timeout 5 tests/ok_test.iyi", "test --timeout x", "test --affected app/lib.iyi", "test --affected nope.iyi", "test --release app", "test -Dmine app", "test --chaos=1 app", "test --chaos-runs 2 app", "test --cached app", "test --fresh app", "test --shard 1/2 tests", "test --shard 3/2 tests", "test --shard zz tests", "test --import-index a=b", "test --export-index a=b", "test --list-imports", "test --clear-imports", "test -p app", "test -v app", "test --run zz app", "test --nonesuch", "test tests/ok_test.iyi --json", ["test", ""])
# tool
g("tool", "tool", "tool nonesuch", "tool f", "tool flags", "tool flags adir", "tool flags flag.iyi", "tool flags cr.cr", "tool flags nope", "tool hierarchy types.iyi", "tool hierarchy -e Animal types.iyi", "tool hierarchy -f json -e Dog types.iyi", "tool hierarchy", "tool types types.iyi", "tool types", "tool types err.iyi", "tool dependencies app/app.iyi", "tool dependencies -f flat app/app.iyi", "tool dependencies -f dot app/app.iyi", "tool dependencies -f mermaid app/app.iyi", "tool dependencies --verbose app/app.iyi", "tool dependencies hello.iyi", "tool dependencies -f zz hello.iyi", "tool context -c types.iyi:15:1 types.iyi", "tool context types.iyi", "tool context -c zz types.iyi", "tool context -f json -c types.iyi:7:5 types.iyi", "tool expand -c macro.iyi:5:1 macro.iyi", "tool expand -f json -c macro.iyi:5:1 macro.iyi", "tool expand -c macro.iyi:1:1 macro.iyi", "tool implementations -c types.iyi:15:8 types.iyi", "tool implementations -f json -c types.iyi:15:8 types.iyi", "tool implementations -c types.iyi:1:1 types.iyi", "tool unreachable types.iyi", "tool unreachable -f json types.iyi", "tool unreachable -f csv types.iyi", "tool unreachable --tallies types.iyi", "tool unreachable --check types.iyi", "tool unreachable -f codecov types.iyi", "tool unreachable hello.iyi", "tool macro_code_coverage macro.iyi", "tool bind hello.iyi")
g("vet", "vet", "vet types.iyi", "vet reach.iyi", "vet hello.iyi", "vet -f json types.iyi", "vet err.iyi", "vet nope.iyi", "vet --tallies types.iyi", "vet app/app.iyi")
g("fmt", "fmt ugly.iyi", "format ugly.iyi", "tool format ugly.iyi", "fmt --check ugly.iyi", "fmt --check hello.iyi", "fmt nope.iyi", "fmt syn.iyi", "fmt adir", "fmt -e adir", "fmt --nonesuch", "fmt cr.cr", "fmt UP.IYI"); g("fmt", "fmt -", "fmt - --stdin-filename a.iyi", "fmt --check -", stdin="x   = 1\n"); g("fmt", "fmt", "fmt --check", cwd="app")
g("fix", "fix", "fix typo.iyi", "fix --json typo.iyi", "fix err.iyi", "fix hello.iyi", "fix nope.iyi", "fix adir", "fix syn.iyi", "fix a b", "fix --nonesuch")
# letters beyond ASCII in names of files, in names and before an error
g("letters", "build çay.iyi", "fix çay.iyi", "fix --json çay.iyi", "build ışık/şeker.iyi", "run ışık/şeker.iyi -- ş ı", "test ışık", "check ışık/yanlış.iyi", "check -f json ışık/yanlış.iyi", "fix ışık/yanlış.iyi", "fmt --check ışık", "vet ışık/şeker.iyi", "tool implementations -c ışık/şeker.iyi:5:6 ışık/şeker.iyi", "tool context -c ışık/şeker.iyi:5:6 ışık/şeker.iyi", "tool hierarchy ışık/şeker.iyi")
g("doc", "doc", "doc app/lib.iyi", "doc --json app/lib.iyi", "doc String", "doc --json String", "doc Nonesuch", "doc nope.iyi", "doc hello.iyi", "doc std/file", "doc adir", "doc a b", "doc --package", "doc --nonesuch", "doc Int32", "doc Nil", "doc Void"); g("doc", "doc --package", "doc lib.iyi", "doc lib", cwd="app")
g("mod", "mod", "mod nonesuch", "mod tidy", "mod tidy x", "mod tidy --check", "mod reach", "mod reach x", "mod release", "mod release 1.0", "mod release v0.1.0", "mod verify", "mod verify x", "mod download", "mod download zz", "mod dump", "mod dump nope", "mod dump hello.iyi", "mod dump adir", "mod diff", "mod diff a b", "mod diff hello.iyi hello.iyi", "mod context", "mod context hello.iyi", "mod context app/app.iyi", "mod context --json app/app.iyi", "mod context app/lib.iyi", "mod context nope.iyi")
g("mod", "mod tidy", "mod tidy --check", "mod reach", "mod release", "mod release v0.1.0", "mod verify", cwd="app"); g("mod", "mod tidy", "mod reach", "mod verify", cwd="brokenapp")
r("mod", "build --emit-iyimod mods -o a.out app.iyi", "mod dump mods/lib.iyimod", "mod dump --declarations mods/lib.iyimod", "mod dump --json mods/lib.iyimod", "mod diff mods/lib.iyimod mods/lib.iyimod", "mod diff --exit-code mods/lib.iyimod mods/lib.iyimod", "build --use-iyimod mods -o b.out app.iyi", cwd="app", name="emit, dump, diff and use an artifact")
g("get", "get", "get nope", "get --check", "get -u", "get example.invalid/a/b", "get example.invalid/a/b@v1.0.0", "get --nonesuch"); g("get", "get --check", "get -u", "get example.invalid/a/b@v1.0.0", "get zz", cwd="app", env={"http_proxy": "http://127.0.0.1:1", "https_proxy": "http://127.0.0.1:1"})
g("init", "init hello2", "init example.com/me/new-app", "init example.com/me/new-app sub", "init hello2 adir", "init hello", "init .", "init", "init class", "init string", "init Foo", "init a b c", "init --force", "init a.b/c/v2 d", ["init", ""], "init x hello.iyi", "init app/v2", ["init", "app2", "a b"], ["init", "app2", "a$b"], ["init", "app2", "it's"]); g("init", "init", cwd="adir"); g("init", "init", cwd="app"); r("init", "init kem k", ["$", "cd k && iyi run kem.iyi && iyi test && iyi check kem.iyi && iyi fmt --check"], name="init then run, test, check, fmt")
g("env", "env", "env IYI_PATH", "env IYI_PATH IYI_CACHE_DIR", "env NOPE", "env -- IYI_PATH", "env CRYSTAL_VERSION", "env --nonesuch", "env IYI_PATH IYI_NOPE"); g("env", "env", env={"IYI_OPTS": "--release -Dx y", "IYI_PATH": "a:b", "IYI_PRIVATE": "z", "IYI_PROXY": "p q", "IYI_LIBRARY_PATH": "$ORIGIN/x"}); g("env", "env", env={"CRYSTAL_OPTS": "--release", "CRYSTAL_PATH": "/a:/b", "CRYSTAL_EXEC_PATH": "/x", "IYI_NOPROXY": "", "IYI_SUMDB": ""})
g("clear_cache", "clear_cache", "clear_cache -v", "clear_cache x", "clear_cache --nonesuch", env={"IYI_CACHE_DIR": "@ROOT@/cc/dd"}); r("clear_cache", "build hello.iyi", "clear_cache -v", ["$", "ls cc; true"], "build hello.iyi", env={"IYI_CACHE_DIR": "@ROOT@/cc"}, name="clear_cache after a build")
g("removed", "bind", "migrate nodir", "daemon status")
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
g("check", "check spawn_line.iyi", "check held.iyi", "check -f json held.iyi", "check kept.iyi", "check old_class.iyi", "check vector.iyi", "check --explain-spawn spawn_raw.iyi", "check -f json spawn_old.iyi", "check --explain-spawn spawn_macro.iyi", "check --explain-spawn spawn_deep.iyi")
# An edit is offered where the hosted compiler offers one: a sentence that says "Did you mean" offers none by saying it.
g("check", "check -f json named.iyi", "check -f json noted.iyi", "check -f json renamed.iyi", "check -f json bounds.iyi", "check -f json offers.iyi")
g("fix", "fix named.iyi", "fix noted.iyi", "fix renamed.iyi", "fix bounds.iyi", "fix offers.iyi")
g("fix", "fix using.iyi", "fix chars.iyi", "fix --json chars.iyi", "fix raw.iyi", "fix marked.iyi", "fix --json marked.iyi", "fix spawn_new.iyi", "fix spawn_old.iyi", "fix latin.iyi", "fix app", "fix old.iyi", "fix --json app/app.iyi", ["fix", ""])

# What a caller can use of a module, and what a release changed of it.
g("doc", "doc prelude", "doc IO", "doc Hash::Entry", "doc std/bit_array", "doc std/nope", "doc app/lib.iyi extra", "doc err.iyi", "doc latin.iyi", "doc --json app", "doc --json app app", "doc --json adir")
g("mod", "mod context --budget 90 app/app.iyi", "mod context --budget 30 app/app.iyi", "mod context --budget x hello.iyi", "mod context --json --budget 9 hello.iyi", "mod context adir", "mod context miss.iyi", "mod context app/app.iyi hello.iyi", "mod context syn.iyi", "mod context old.iyi")
SURFACE = r"""set -e
mkdir -p shop/deep; cd shop
cat > money.iyi <<'X'
module shop/money

# An amount.
#
# In cents.
pub struct Money
  # The cents.
  getter cents : Int32

  def initialize(@cents : Int32)
  end

  # Adds, `1 + 2`.
  def +(other : Money) : Money
    Money.new(@cents + other.cents)
  end

  protected def secret : Int32
    @cents
  end

  private def hidden : Int32
    secret
  end

  # Each cent.
  def each_cent(& : Int32 -> Nil) : Nil
    @cents.times { |cent| yield cent }
  end
end

# What has a price.
pub trait Priced
  # The price.
  abstract def price : Money

  def dear? : Bool
    price.cents > 100
  end
end

impl Priced for Money
  def price : Money
    self
  end
end

pub class Basket(T)
  # A line.
  struct Line
    getter count : Int32 = 1
  end

  @items : Array(T) = [] of T

  def self.of(item : T) : Basket(T)
    basket = Basket(T).new
    basket.add(item)
    basket
  end

  def add(item : T) : Nil
    @items << item
  end

  def size : Int32
    @items.size
  end
end

pub enum Coin
  One = 1
  Five = 5

  def heavy? : Bool
    value > 1
  end
end

# The most a basket holds.
pub MOST = 5 + 2
pub Money::ZERO = Money.new(0)
pub alias Price = Money | Int32

pub def total(prices : Array(Money), *, tax : Int32 = 0) : Money
  sum = Money::ZERO
  prices.each { |price| sum = sum + price }
  Money.new(sum.cents + tax)
end

def rounded(cents : Int32) : Int32
  cents // 5 * 5
end

# Prints it.
pub macro show(money)
  puts(({{ money }}).cents)
end

{% if flag?(:windows) %}
  pub PLACE = "there"
{% else %}
  pub PLACE = "here"
{% end %}

Shelf.fill(3)

class Shelf
  @@held : Int32 = 0

  def self.fill(count : Int32) : Nil
    @@held = count
  end
end
X
cat > deep/face.iyi <<'X'
module shop/deep/face

pub import shop/money
import shop/money::{Money, total}
import std/set

pub def nothing : Money
  Money.new(0)
end

class ::String
  # In cents.
  def cents : ::Shop::Money::Money
    ::Shop::Money::Money.new(size)
  end
end
X
cat > main.iyi <<'X'
module shop/main

import shop/money::{Basket, Coin, MOST, PLACE, show}
import shop/deep/face::{nothing}

basket = Basket.of("ab".cents)
basket.add(nothing)
show("abc".cents + nothing)
puts basket.size, MOST, PLACE, Coin::Five.heavy?, ("abcd".cents).price.cents
X
"""
r("doc", ["$", SURFACE], "doc shop/money", "doc shop/deep/face.iyi", "mod context shop/main.iyi", "mod context --json shop/main.iyi", "mod context --budget 400 shop/main.iyi", name="the surface of a module")
# A module the compiler reads twice, here for a pointer to a local given another type after it: the second reading is to
# look for the module where the first did, and not beside the entry that asks for it.
REREAD = r"""set -e
mkdir -p till/shop; cd till
printf 'module example.com/me/shop\n' > iyi.mod
printf 'module shop/coin\n\npub def cents : Int32\n  5\nend\n' > shop/coin.iyi
cat > shop/tally.iyi <<'X'
@[Unsafe("reads a local through its address")]
module shop/tally

import shop/coin::{cents}

pub def tally : Int32
  seen = cents
  at = pointerof(seen)
  seen = "all"
  at.value.is_a?(String) ? 2 : 1
end
X
printf 'module shop/main\n\nimport shop/tally::{tally}\n\nputs tally\n' > shop/main.iyi
"""
r("doc", ["$", REREAD], *[["$", "cd till && iyi " + line] for line in ("doc shop/tally.iyi", "doc shop/tally", "doc --json .", "mod context shop/main.iyi")], name="the surface of a module typed twice")
r("mod", ["$", SURFACE], "build --target x86_64-unknown-linux-gnu --no-codegen --emit-iyimod mods shop/main.iyi", "mod dump mods/shop/money.iyimod", "mod dump --declarations mods/shop/money.iyimod", "mod dump --json mods/shop/deep/face.iyimod",
  ["$", "rm -r shop/deep shop/money.iyi"], "build --no-codegen --target x86_64-unknown-linux-gnu shop/main.iyi", "build --no-codegen --target x86_64-unknown-linux-gnu --use-iyimod mods shop/main.iyi", "doc shop/money", "mod context shop/main.iyi", "build --target x86_64-unknown-linux-gnu shop/main.iyi", ["$", "rm -r mods"], name="a module that is an artifact alone")
r("mod", ["$", SURFACE], "build --target x86_64-unknown-linux-gnu --no-codegen --emit-iyimod mods shop/main.iyi", ["$", "sed -i 's/cents \\/\\/ 5/cents \\/\\/ 9/' shop/money.iyi"], "build --no-codegen --target x86_64-unknown-linux-gnu --use-iyimod mods shop/main.iyi",
  "build --target x86_64-unknown-linux-gnu --no-codegen --use-iyimod mods --emit-iyimod mods shop/main.iyi", "build --no-codegen --target x86_64-unknown-linux-gnu --use-iyimod mods shop/main.iyi", ["$", "cp mods/shop/money.iyimod mods/shop/deep/face.iyimod"], "build --no-codegen --target x86_64-unknown-linux-gnu --use-iyimod mods shop/main.iyi",
  ["$", "rm shop/money.iyi; head -c 300 mods/shop/deep/face.iyimod > mods/shop/money.iyimod"], "build --no-codegen --target x86_64-unknown-linux-gnu --use-iyimod mods shop/main.iyi", ["$", "rm -r mods"], name="an artifact that is not its module")
# In the package `.../shop`, `module tally` is `Shop::Tally`, and so is `module shop/tally`: what the second imports stays
# the module's after the first is read.
ONE_UNIT = r"""set -e
mkdir -p one/shop; cd one
printf 'module example.com/me/shop\n' > iyi.mod
printf 'module shop/coin\n\npub def cents : Int32\n  5\nend\n' > shop/coin.iyi
printf 'module shop/tally\n\nimport shop/coin::{cents}\n\npub def sum : Int32\n  cents\nend\n' > shop/tally.iyi
printf 'module tally\n\npub class Tally\n  property n : Int32 = 0\nend\n' > tally.iyi
"""
r("doc", ["$", ONE_UNIT], ["$", "cd one && iyi doc --json ."], name="two files of a package that are one module")
# A `lib ::X` is outside the module that writes it; its functions are listed with the module's surface.
LIBS = r"""set -e
mkdir libs; cd libs
cat > bound.iyi <<'X'
@[Unsafe("binds C")]
module bound

lib ::LibThing
  # The value without its sign.
  fun abs(n : Int32) : Int32
  fun printf(format : UInt8*, ...) : Int32
end

pub def size(n : Int32) : Int32
  LibThing.abs(n)
end
X
printf 'module use\n\nimport bound::{size}\n\nputs size(-3)\n' > use.iyi
"""
r("doc", ["$", LIBS], ["$", "cd libs && iyi doc bound.iyi && iyi mod context use.iyi"], name="the libs a module declares outside itself")
RELEASES = r"""set -e
export GIT_AUTHOR_DATE='2026-01-02T03:04:05Z' GIT_COMMITTER_DATE='2026-01-02T03:04:05Z' GIT_CONFIG_GLOBAL=/dev/null
ci() { git add -A; git -c user.name=a -c user.email=a@b commit -q -m "$1"; [ -z "$2" ] || git tag "$2"; }
R=$PWD; mkdir -p mirror/example.com/me/kit/kit; cd mirror/example.com/me/kit; git init -q -b main .
printf 'module example.com/me/kit
' > iyi.mod
printf 'module kit

pub LIMIT = 5

pub def greeting : String
  "a1"
end

pub def scale(x : Int32) : Int32
  x
end

pub def old : Int32
  1
end

pub enum Color
  Red
  Blue
end

pub trait Shape
  abstract def area : Int32
end
' > kit.iyi; ci one v0.1.0
printf 'module kit/extra

pub def more : Int32
  1
end
' > kit/extra.iyi; ci two v0.1.1
printf 'module kit

pub def greeting(name : String) : String
  name
end

pub def scale(x : Int32, by : Int32 = 2) : Int32
  x * by
end

pub enum Color
  Red
  Green
end

pub trait Shape
  abstract def area : Int32
  abstract def side : Int32
end
' > kit.iyi; ci three ''
mkdir -p "$R/user"; cd "$R/user"; printf 'module user
' > iyi.mod; printf 'module user

import example.com/me/kit::{greeting, scale, LIMIT}

# greeting
puts greeting
puts scale(LIMIT) # old
' > user.iyi
"""
KIT = "cd mirror/example.com/me/kit && "
r("packages", ["$", RELEASES], *[["$", KIT + c] for c in ("iyi mod release", "iyi mod release v0.1.0", "iyi mod release v0.1.2", "iyi mod release v0.2.0", "iyi mod release v1.0.0", "iyi mod release v2.0.0", "echo >> iyi.mod; iyi mod release v0.0.1", "iyi doc --json", "git worktree list | wc -l")], name="what the next release has to be", **M)
# Nothing is gone from the module, and whoever implements its trait has one more method to write.
r("packages", ["$", RELEASES], ["$", KIT + "git tag v0.2.0; sed -i 's/  abstract def side.*/&\\n  abstract def corners : Int32/' kit.iyi; git -c user.name=a -c user.email=a@b commit -qam four; iyi mod release"], name="a release that asks more of an implementer", **M)
r("packages", ["$", RELEASES], ["$", KIT + "git tag v0.2.0"], *[["$", "cd user && " + c] for c in ("iyi get example.com/me/kit@v0.1.1", "iyi doc example.com/me/kit", "iyi mod context user.iyi", "iyi get example.com/me/kit", "iyi get example.com/me/kit@v0.1.0", "iyi doc example.com/me/kit/kit/extra")], name="what a get changes in what the project uses", **M)
MOVES = r"""mkdir -p work
cat > work/tally.iyi <<'X'
module work/tally

pub struct Tally
  getter n : Int32

  def initialize(@n : Int32)
  end
end
X
cat > work/job.iyi <<'X'
module work/job

import work/tally::{Tally}

pub def go(tally : Tally) : Nil
  group do |g|
    g.spawn { puts tally.n }
    g.spawn(unit: :same) { puts tally.n }
    nil
  end
end
X
cat > work/main.iyi <<'X'
module work/main

import work/job::{go}
import work/tally::{Tally}

go(Tally.new(3))
X
"""
EMIT = "build --target x86_64-unknown-linux-gnu --no-codegen --emit-iyimod mods work/main.iyi"
r("mod", ["$", MOVES], EMIT, ["$", "sed -i 's/struct Tally/class Tally/; s/getter/property/' work/tally.iyi"], EMIT, ["$", "sed -i 's/class Tally/struct Tally/; s/property/getter/' work/tally.iyi"], EMIT, ["$", "rm -r mods"], name="a spawn that changed sides since the artifact was written")

# A signal to `iyi run` or `iyi test` alone, as an editor or a service manager sends one. Each script says how iyi ended,
# whether the program outlived it, and what was printed.
ENDING = r"""cat > waits.iyi <<'X'
import std/file::{File}
import std/process::{Process}
import std/signal::{Signal}

group do |g|
  if Program.args[0]? == "asks"
    g.spawn(unit: :same) do
      Signal.wait(Signal::TERM)
      puts "bye"
      exit(7)
      0
    end
  end
  sleep(200)
  File.write("pid", Process.pid.to_s)
  sleep(60000)
end
X
cp waits.iyi waits_test.iyi
# A program that ended and that nobody has collected still takes a signal: in CI's container nothing collects an orphan.
lives() {
  kill -0 $1 2>/dev/null || return 1
  case "$(cat /proc/$1/stat 2>/dev/null)" in *") Z "*) return 1;; esac
}
ends() {
  signal=$1; shift
  "$@" > said 2>&1 &
  runner=$!
  while [ ! -s pid ] && kill -0 $runner; do sleep 0.1; done
  kill -$signal $runner
  # One that takes no notice, as a shell that ignores the signal has it started, is not waited for.
  (sleep 20; kill -9 $runner) >/dev/null 2>&1 &
  wait $runner 2>/dev/null
  echo "$signal: ended $?"
  { kill $!; wait $!; } 2>/dev/null
  tries=0
  while lives $(cat pid) && [ $tries -lt 20 ]; do sleep 0.1; tries=$((tries + 1)); done
  lives $(cat pid) && kill -9 $(cat pid) && echo "the program is left"
  cat said
  rm -f said pid
}
"""
r("run", ["$", ENDING + "ends TERM iyi run waits.iyi -- asks; ends HUP iyi run waits.iyi -- asks; ends TERM iyi run waits.iyi"], ["$", "rm waits*.iyi"], name="a run told to end ends its program")
r("test", ["$", ENDING + "for signal in TERM HUP; do ends $signal iyi test waits_test.iyi; done"], ["$", "rm -r waits*.iyi $TMPDIR/iyi-test*"], name="a test run told to end ends its tests")

# A program as an object, for this host's linker and another one's.
r("build flags", "build --cross-compile --link-flags -lm crash.iyi", ["$", "readelf -SW crash.o | grep -o 'note.GNU-stack *PROGBITS'; cc crash.o -o linked -lm -rdynamic && { ./linked; echo ran $?; }"], ["$", "rm linked"], name="an object of a program is linked by the host's linker")
r("build flags", "build --cross-compile wide.iyi", ["$", "cc wide.o -o linked -rdynamic && ./linked"], ["$", "rm linked"], name="an object brings the runtime its program calls")
r("build flags", "build --emit obj -o adir/prog args.iyi", ["$", "cc adir/prog.o -o linked -rdynamic && echo in | ./linked a; echo $?; echo in | ./adir/prog a; echo $?"], ["$", "rm linked"], name="an object beside the program")
r("build flags", *[f"build --cross-compile --target {t} hello.iyi" for t in ("x86_64-pc-windows-msvc", "x86_64-linux-gnu", "arm64-apple-macosx14.0", "zz")], "build --cross-compile --target x86_64-pc-windows-msvc --no-debug --link-flags /VERBOSE -o w hello.iyi",
  "build --cross-compile --static -o b.o hello.iyi", "build --cross-compile --release hello.iyi", "build --cross-compile --no-codegen hello.iyi", "build --mattr +avx2,-bmi --emit obj --no-codegen hello.iyi", name="objects of other targets")
g("build flags", "build --target aarch64-unknown-linux-gnu --no-codegen flag.iyi", "check --prelude nope hello.iyi")

MACROS = r"""cat > macros.iyi <<'X'
macro pick(kind, *rest)
  {% if kind == "a" %}
    puts "a"
  {% elsif kind == "b" %}
    puts "b"
  {% else %}
    puts {{ kind }}
  {% end %}
  {% for word, at in rest %}
    puts {{ at }}, {{ word }}
  {% end %}
end

macro one_line(flag)
  {% if flag %}puts "yes"{% else %}puts "no"{% end %}
  {{ flag ? 1 : 2 }}
  {% shown = flag && 3 %}
  {% other = flag || 4 %}
  puts {{ shown }}, {{ other }}
  {% puts "x" if false %}
end

macro lists
  {% names = ["x", "y"].map { |name| name.upcase } %}
  {% for name in names %}
    puts {{ name }}
  {% end %}
  {% for name in [] of Nil %}
    puts "never"
  {% end %}
  {% unless names.empty? %}
    puts {{ names.size }}
  {% end %}
  {% pairs = {"a" => 1, "b" => 2} if false %}
end

macro never
  puts "never"
end

{% if flag?(:nowhere) %}
  puts "nowhere"
{% else %}
  puts "here"
{% end %}

class Holder
  {% for name in %w(first second) %}
    def {{ name.id }} : String
      {{ name }}
    end
  {% end %}
end

pick("a")
pick("b", 1, 2)
pick("c")
one_line(true)
one_line(false)
lists
puts Holder.new.first
X
cat > stops.iyi <<'X'
macro stops(x)
  {% if x == 1 %}
    {% raise "no" %}
  {% end %}
  puts {{ x }}
end

stops(2)
X
"""
r("tool", ["$", MACROS], "tool macro_code_coverage macros.iyi", "tool macro_code_coverage -i macros.iyi stops.iyi", "tool macro_code_coverage -e macros.iyi macros.iyi", "tool macro_code_coverage hello.iyi", "run macros.iyi", name="how often the lines of macros ran")

# What an agent asks, a line a message.
ASKED = r"""{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}

{"jsonrpc":"2.0","id":"p","method":"ping"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
[{"jsonrpc":"2.0","id":2,"method":"ping"}]
42
{"id":3}
{"jsonrpc":"2.0","id":4,"method":"nope"}
{"jsonrpc":"2.0","method":"nope"}
{not json
{"id":5,"method":"tools/call","params":[1]}
{"id":6,"method":"tools/call","params":{"name":"check","arguments":7}}
{"id":7,"method":"tools/call","params":{}}
{"id":8,"method":"tools/call","params":{"name":"lint"}}
{"id":9,"method":"tools/call","params":{"name":"check"}}
{"id":10,"method":"tools/call","params":{"name":"check","arguments":{"file":"hello.iyi"}}}
{"id":11,"method":"tools/call","params":{"name":"check","arguments":{"file":"err.iyi"}}}
{"id":12,"method":"tools/call","params":{"name":"check","arguments":{"file":"gone.iyi"}}}
{"id":13,"method":"tools/call","params":{"name":"fix","arguments":{"file":"typo.iyi"}}}
{"id":14,"method":"tools/call","params":{"name":"context","arguments":{"file":"app/app.iyi"}}}
{"id":15,"method":"tools/call","params":{"name":"test","arguments":{"path":"tests","run":"zz"}}}
{"id":16,"method":"tools/call","params":{"name":"test","arguments":{"path":"app","affected":["app/lib.iyi"]}}}
{"id":17,"method":"tools/call","params":{"name":"doc","arguments":{"target":"Int32"}}}
{"id":18,"method":"tools/call","params":{"name":"doc","arguments":{"target":"Nonesuch"}}}
{"id":19,"method":"tools/call","params":{"name":"doc"}}
{"id":22,"method":"tools/call","params":{"name":"guide"}}
{"id":23,"method":"tools/call","params":{"name":"guide","arguments":{"topic":"errors"}}}
{"id":24,"method":"tools/call","params":{"name":"guide","arguments":{"topic":"modulez"}}}
{"id":20,"method":"shutdown"}
{"id":21,"method":"ping"}
"""
r("mcp", ["$", "cat > asked <<'X'\n" + ASKED + "X\n"], ["$", "iyi mcp < asked"], ["$", "head -2 asked | iyi mcp"], ["$", "iyi mcp </dev/null"], name="the verbs as tools over a stream")

# An error in a def that several others call, in a loop and by way of others, is told once and where it is.
AGAIN = r"""cat > again.iyi <<'X'
class Source
  @base : Int64 = 0_i64
  @step : Int32 = 1

  def move : Bool
    @base = {@base, @base}[2]
    true
  end

  def one : Int32
    n = 0
    while n < 3
      n += 1 if move
    end
    n
  end

  def two : Int32
    n = 0
    while n < 3
      n += 1 if move
    end
    n
  end
end

class Reader
  def initialize(@source : Source)
  end

  def opened(at : Int64, by : Int32) : Int32
    late = {at, by}[2]
    n = 0
    while n < 3
      n += @source.one
      n += @source.two
    end
    n
  end

  def first : Int32
    n = 0
    while n < 3
      n += @source.one
    end
    n
  end

  def second : Int32
    n = 0
    while n < 3
      n += @source.two
    end
    n
  end
end

puts 1
X
"""
r("check", ["$", AGAIN], "check again.iyi", "check --error-trace again.iyi", "check -f json again.iyi", name="an error several defs run into")
# A project's entry file, clean, doctor, the module graph and results that must be used.
g("project", "run .", "build .", "run . -- a b", "check .", "run --sandbox", cwd="proj"); g("project", "run . -- a b", "run --release .", cwd="proj2"); g("project", "run .", "build .", cwd="proj3")
g("project", "run .", "build .", "run --sandbox .", cwd="adir"); g("project", "run .", "build .", cwd="brokenapp"); g("project", ".", "run hello.iyi .", "clean", "clean --dry-run", "clean -h", "clean --nonesuch", "clean x", "clean --dry-run --help", "doctor --help", "doctor x", "doctor")
g("help", "help clean", "help doctor", "clean --help", "mod graph --help", "mod why --help")
r("clean", ["$", "iyi build a.iyi && iyi build b.iyi -o sub/b && iyi build c.iyi && iyi build a.iyi -o ../outside && iyi build b.iyi -o moved && mv moved away && ln -s away moved"], ["$", "echo x >> c; iyi clean --dry-run | sort"], ["$", "cd sub && iyi clean"], ["$", "iyi clean | sort; ls | grep -v dwarf"], ["$", "iyi clean; ls sub; iyi build a.iyi"], cwd="proj4", name="clean removes what was built here")
g("mod", "mod graph", "mod graph x", "mod why", "mod why a b", "mod why example.com/a", ["mod", "why", "x y"]); g("mod", "mod graph", "mod why example.com/a", cwd="app"); g("mod", "mod graph", "mod why example.com/a", cwd="brokenapp")
m("graph and why", "iyi mod graph", "iyi get example.com/me/libb", "iyi mod graph", "iyi mod why example.com/me/liba", "iyi get example.com/me/liba", "iyi mod graph", "iyi mod why example.com/me/liba", "iyi mod why example.com/me/libb", "iyi mod why user", "iyi mod why example.com/me/nope", "cat iyi.mod iyi.sum")
g("must use", "check must.iyi", "check --error-on-warnings must.iyi", "check -f json must.iyi", "check --warnings none must.iyi", "check must_methods.iyi", "check -f json must_methods.iyi", "check must_macro.iyi", "check must_bad.iyi", "build must.iyi")
r("must use", ["$", "iyi check must_own.iyi 2>&1 | grep -c 'must be used'"], name="each expansion of a macro is told")
# The reason for a first run names a receipt another line left in the cache: this one has a cache of its own.
r("test", "test --explain app", env={"IYI_CACHE_DIR": "@ROOT@/cache"}, name="test --explain app")
# A test that passed is answered from its receipt until something of it changes; one that is told something is run each time.
r("test", "test --cached tests/ok_test.iyi", "test --cached tests/ok_test.iyi", "test --cached tests/ok_test.iyi", "test --cached tests", "test --fresh --explain tests/ok_test.iyi", name="a pass answered from its receipt")
g("test", "test --cached --fresh app", "test --cached --run a app", "test --cached -v app", "test --cached --release app", "test --cached --chaos app", "test --cached --shard 1/2 tests")
r("packages", ["$", "mkdir user && cd user && printf 'module user\n' > iyi.mod && printf 'module user\n\nimport example.com/me/libb::{twice}\nputs twice(2)\n' > user.iyi && iyi check user.iyi; iyi run user.iyi; iyi check -f json user.iyi"], name="an import no requirement covers", **M)

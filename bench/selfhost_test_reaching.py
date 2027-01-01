#!/usr/bin/env python3
"""Exercise `iyi test --list --reaching` on the self-hosted and the hosted compiler, which must answer alike."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
COMPILERS = [("self-hosted", Path(sys.argv[1]).resolve()), ("hosted", Path(sys.argv[2]).resolve())]
ENV = os.environ.copy()
ENV.pop("CRYSTAL_PATH", None)
ENV["IYI_PATH"] = str(ROOT / "src")


def run(iyi, cwd, arguments):
    return subprocess.run([str(iyi), "test", *arguments], cwd=cwd, env=ENV, text=True, capture_output=True)


def listed(cwd, name, paths, label, expected=None, broken=False, affected=None, skipped=0):
    paths = [paths] if isinstance(paths, str) else paths
    expected = paths if expected is None else expected
    wanted = {"reaching": label, "tests": [{"file": path} for path in expected], "skipped": skipped}
    if broken:
        wanted["tests"][0]["type_checks"] = False
    arguments = ["--list", "--reaching", name, "--json", *paths]
    if affected:
        arguments += ["--affected", affected]
    for compiler, iyi in COMPILERS:
        result = run(iyi, cwd, arguments)
        try:
            actual = json.loads(result.stdout)
        except ValueError:
            actual = None
        if result.returncode != 0 or actual != wanted:
            raise AssertionError(f"{compiler} {name}: expected {wanted!r}, got exit {result.returncode}, {result.stdout!r}, {result.stderr!r}")
        if broken and not result.stderr.startswith(f"{expected[0]} does not type-check, so it is listed: can't find module 'app/greeter'."):
            raise AssertionError(f"{compiler} {name}: unexpected type-check diagnostic {result.stderr!r}")
    print(f"  {name}: listed {', '.join(expected) or 'nothing'}", flush=True)


def refused(cwd, arguments, needles):
    for compiler, iyi in COMPILERS:
        result = run(iyi, cwd, arguments)
        if result.returncode == 0 or not all(needle in result.stderr for needle in needles):
            raise AssertionError(f"{compiler} {arguments!r}: expected refusal naming {needles!r}, got exit {result.returncode}, {result.stdout!r}, {result.stderr!r}")
    print(f"  {' '.join(arguments)}: refused", flush=True)


listed(ROOT, "Box#show", "test/language/generic_impl_test.iyi", "Test::Language::GenericImplTest::Box#show")
listed(ROOT, "Pair#show", "test/language/generic_multi_test.iyi", "Test::Language::GenericMultiTest::Pair#show")
listed(ROOT, "Array#[]", "test/language/index_format_test.iyi", "Array#[]")
listed(ROOT, "Range#each", "test/language/each_break_value_test.iyi", "Range#each")
listed(ROOT, "Closer#seen", "test/language/defer_call_test.iyi", "Test::Language::DeferCallTest::Closer#seen")
refused(ROOT, ["--list", "--reaching", "eq", "test/language/dyn_namespaced_super_test.iyi"], ["App::Cmp::Eq#eq", "User#eq"])
listed(ROOT, "app/greeter::polite", "test/language/exported_import/import_test.iyi", "App::Greeter.polite", broken=True)
# `--list` names a store action it cannot go with: it runs no test, so neither does the store's.
refused(ROOT, ["--list", "--list-imports"], ["--list-imports"])
refused(ROOT, ["--list", "--reaching", "eq", "--list-imports"], ["--list-imports"])

FIXTURES = {
    "module_test.iyi": """module module_test
module Layer(T)
  def self.ping : Int32
    5
  end
end
test "generic module" do
  assert_eq 5, Layer(Int32).ping
end
""",
    "class_test.iyi": """module class_test
class Crate(T)
  def self.label : Int32
    7
  end
end
test "generic class" do
  assert_eq 7, Crate(Int32).label
end
""",
    "nested_test.iyi": """module nested_test
module Outer
  class Inner(T)
    def value : Int32
      9
    end
  end
end
test "nested generic" do
  assert_eq 9, Outer::Inner(Int32).new.value
end
""",
    # A prelude type no test spells: `inspect` builds its answer with String::Builder.
    "spells_test.iyi": 'module spells_test\ntest "names String" do\n  x : String = "a"\n  assert_eq 1, x.bytesize\nend\n',
    "inspects_test.iyi": 'module inspects_test\ntest "inspects" do\n  assert_eq 3, "q".inspect.bytesize\nend\n',
    # A generic type spelled with its arguments by a test that does not run it.
    "box.iyi": "module box\npub class Box(T)\n  def initialize(@value : T)\n  end\n\n  def show : T\n    @value\n  end\nend\n",
    "quoted_test.iyi": 'module quoted_test\nimport box::{Box}\n# Box(Int32) is only named here.\ntest "nothing" do\n  assert_eq 1, 1\nend\n',
    "shown_test.iyi": 'module shown_test\nimport box::{Box}\ntest "shows" do\n  assert_eq 1, Box.new(1).show\nend\n',
    # A module's type is spelled by nothing that imports it by path.
    "app/greeter.iyi": "module app/greeter\npub def polite : Int32\n  1\nend\n",
    "named_test.iyi": 'module named_test\n# App::Greeter is only named here.\ntest "nothing" do\n  assert_eq 1, 1\nend\n',
    "polite_test.iyi": 'module polite_test\nimport app/greeter::{polite}\ntest "polite" do\n  assert_eq 1, polite\nend\n',
    # A module path of one segment, and a def of a file with no header.
    "solo.iyi": "module solo\npub def fn : Int32\n  1\nend\n",
    "solo_test.iyi": 'module solo_test\nimport solo::{fn}\ntest "fn" do\n  assert_eq 1, fn\nend\n',
    "script_test.iyi": 'def helper : Int32\n  2\nend\n\ntest "helper" do\n  assert_eq 2, helper\nend\n',
    # Defs that share one place in the source: two getters, and one macro's two classes.
    "twin.iyi": """module twin
pub class Xa
  getter v

  def initialize(@v : Int32)
  end
end

pub class Yb
  getter v

  def initialize(@v : Int32)
  end
end

macro both(name)
  pub class {{name.id}}
    def who : Int32
      1
    end
  end
end

both Ma
both Mb
""",
    "x_test.iyi": 'module x_test\nimport twin::{Xa, Ma}\ntest "x" do\n  assert_eq 1, Xa.new(1).v\n  assert_eq 1, Ma.new.who\nend\n',
    "y_test.iyi": 'module y_test\nimport twin::{Yb, Mb}\ntest "y" do\n  assert_eq 1, Yb.new(1).v\n  assert_eq 1, Mb.new.who\nend\n',
    # A trait's default def runs on each type that implements the trait.
    "greet.iyi": """module greet
pub trait Greet
  def hi : Int32
    1
  end
end

pub class Ada
end

pub class Bob
end

impl Greet for Ada
end

impl Greet for Bob
end
""",
    "ada_test.iyi": 'module ada_test\nimport greet::{Ada}\ntest "ada" do\n  assert_eq 1, Ada.new.hi\nend\n',
    "bob_test.iyi": 'module bob_test\nimport greet::{Bob}\ntest "bob" do\n  assert_eq 1, Bob.new.hi\nend\n',
    # A `new` and a def a subclass inherits.
    "shape.iyi": "module shape\npub class Shape\n  def initialize(@n : Int32)\n  end\n\n  def n : Int32\n    @n\n  end\nend\n\npub class Round < Shape\nend\n",
    "round_test.iyi": 'module round_test\nimport shape::{Round}\ntest "round" do\n  assert_eq 1, Round.new(1).n\nend\n',
    # What runs a def other than a call written where it is: a proc literal, a proc pointer, a generic
    # instance's own copy of an initializer.
    "indirect.iyi": """module indirect
pub def written : Int32
  1
end

pub def pointed : Int32
  2
end

pub def seed : Int32
  3
end

pub class Gen(T)
  @n : Int32 = seed

  def n : Int32
    @n
  end
end
""",
    "indirect_test.iyi": """module indirect_test
import indirect::{Gen, written, pointed}
test "indirect" do
  first = -> { written }
  second = ->pointed
  assert_eq 1, first.call
  assert_eq 2, second.call
  assert_eq 3, Gen(Int32).new.n
end
""",
    "other.iyi": "module other\npub def unrelated : Int32\n  0\nend\n",
}

with tempfile.TemporaryDirectory(prefix="iyi-reaching-") as directory:
    work = Path(directory)
    ENV["IYI_PATH"] = os.pathsep.join([str(ROOT / "src"), str(work)])
    for name, content in FIXTURES.items():
        (work / name).parent.mkdir(exist_ok=True)
        (work / name).write_text(content, encoding="utf-8")
    listed(work, "Layer.ping", "module_test.iyi", "ModuleTest::Layer.ping")
    listed(work, "Crate.label", "class_test.iyi", "ClassTest::Crate.label")
    listed(work, "Outer::Inner#value", "nested_test.iyi", "NestedTest::Outer::Inner#value")
    listed(work, "String::Builder#<<", ["spells_test.iyi", "inspects_test.iyi"], "String::Builder#<<", ["inspects_test.iyi"])
    listed(work, "Box(Int32)#show", ["quoted_test.iyi", "shown_test.iyi"], "Box::Box#show", ["shown_test.iyi"])
    listed(work, "App::Greeter.polite", ["named_test.iyi", "polite_test.iyi"], "App::Greeter.polite", ["polite_test.iyi"])
    listed(work, "solo::fn", "solo_test.iyi", "Solo.fn")
    listed(work, "script_test::helper", "script_test.iyi", "script_test::helper")
    listed(work, "Xa#v", ["x_test.iyi", "y_test.iyi"], "Twin::Xa#v", ["x_test.iyi"])
    listed(work, "Ma#who", ["x_test.iyi", "y_test.iyi"], "Twin::Ma#who", ["x_test.iyi"])
    listed(work, "Ada#hi", ["ada_test.iyi", "bob_test.iyi"], "Greet::Ada#hi", ["ada_test.iyi"])
    listed(work, "Greet#hi", ["ada_test.iyi", "bob_test.iyi"], "Greet::Greet#hi")
    listed(work, "Round.new", "round_test.iyi", "Shape::Round.new")
    listed(work, "Round#n", "round_test.iyi", "Shape::Round#n")
    for name in ["written", "pointed", "seed"]:
        listed(work, f"indirect::{name}", "indirect_test.iyi", f"Indirect.{name}")
    # `--affected` left no test: an empty list, not a name nobody defines.
    listed(work, "Round#n", "round_test.iyi", "Round#n", [], affected="other.iyi", skipped=1)

print("SELFHOST TEST REACHING PASSED")

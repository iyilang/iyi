#!/usr/bin/env python3
"""Exercise `iyi test --list --reaching` with the self-hosted compiler."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
IYI = Path(sys.argv[1]).resolve()
ENV = os.environ.copy()
ENV.pop("CRYSTAL_PATH", None)
ENV["IYI_PATH"] = str(ROOT / "src")


def run(cwd, name, path):
    result = subprocess.run(
        [str(IYI), "test", "--list", "--reaching", name, "--json", str(path)],
        cwd=cwd, env=ENV, text=True, capture_output=True,
    )
    return result


def listed(cwd, name, path, label, broken=False):
    result = run(cwd, name, path)
    expected = {"reaching": label, "tests": [{"file": str(path)}], "skipped": 0}
    if broken:
        expected["tests"][0]["type_checks"] = False
    try:
        actual = json.loads(result.stdout)
    except ValueError:
        actual = None
    if result.returncode != 0 or actual != expected:
        raise AssertionError(f"{name}: expected {expected!r}, got exit {result.returncode}, {result.stdout!r}, {result.stderr!r}")
    if broken and not result.stderr.startswith(f"{path} does not type-check, so it is listed: can't find module 'app/greeter'."):
        raise AssertionError(f"{name}: unexpected type-check diagnostic {result.stderr!r}")
    print(f"  {name}: listed {path}", flush=True)


def ambiguous(cwd, name, path, labels):
    result = run(cwd, name, path)
    if result.returncode != 1 or not all(label in result.stderr for label in labels):
        raise AssertionError(f"{name}: expected ambiguity {labels!r}, got exit {result.returncode}, {result.stdout!r}, {result.stderr!r}")
    print(f"  {name}: ambiguous definitions refused", flush=True)


listed(ROOT, "Box#show", "test/language/generic_impl_test.iyi", "Test::Language::GenericImplTest::Box#show")
listed(ROOT, "Pair#show", "test/language/generic_multi_test.iyi", "Test::Language::GenericMultiTest::Pair#show")
listed(ROOT, "Array#[]", "test/language/index_format_test.iyi", "Array#[]")
listed(ROOT, "Range#each", "test/language/each_break_value_test.iyi", "Range#each")
listed(ROOT, "Closer#seen", "test/language/defer_call_test.iyi", "Test::Language::DeferCallTest::Closer#seen")
ambiguous(ROOT, "eq", "test/language/dyn_namespaced_super_test.iyi", ["App::Cmp::Eq#eq", "User#eq"])
listed(ROOT, "app/greeter::polite", "test/language/exported_import/import_test.iyi", "App::Greeter.polite", broken=True)

with tempfile.TemporaryDirectory(prefix="iyi-reaching-") as directory:
    work = Path(directory)
    ENV["IYI_PATH"] = os.pathsep.join([str(ROOT / "src"), str(work)])
    fixtures = {
        "module_test.iyi": "module module_test\nmodule Layer(T)\n  def self.ping : Int32\n    5\n  end\nend\ntest \"generic module\" do\n  assert_eq 5, Layer(Int32).ping\nend\n",
        "class_test.iyi": "module class_test\nclass Crate(T)\n  def self.label : Int32\n    7\n  end\nend\ntest \"generic class\" do\n  assert_eq 7, Crate(Int32).label\nend\n",
        "nested_test.iyi": "module nested_test\nmodule Outer\n  class Inner(T)\n    def value : Int32\n      9\n    end\n  end\nend\ntest \"nested generic\" do\n  assert_eq 9, Outer::Inner(Int32).new.value\nend\n",
    }
    for name, content in fixtures.items():
        (work / name).write_text(content, encoding="utf-8")
    listed(work, "Layer.ping", "module_test.iyi", "ModuleTest::Layer.ping")
    listed(work, "Crate.label", "class_test.iyi", "ClassTest::Crate.label")
    listed(work, "Outer::Inner#value", "nested_test.iyi", "NestedTest::Outer::Inner#value")

print("SELFHOST TEST REACHING PASSED")

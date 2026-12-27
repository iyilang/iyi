#!/usr/bin/env python3
"""Asks `iyi lsp` the questions that need the whole workspace, on a copy of bench/fixtures/lsp_workspace, and asserts on
every answer: what references find where one program of all the files is not what each file alone is, that a hover is
answered while the workspace is read, that a cancel ends the reading, what an edit makes stale, and that a rename leaves a
workspace that says what it said.

  lsp_workspace.py IYI [CHECK...]
"""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "lib"))
from children import children, resident, stop
LIMIT = 300


def path_of(uri):
    """The file an answer names: `file:///C:/..` on Windows."""
    return pathlib.Path(urllib.request.url2pathname(urllib.parse.urlparse(uri).path))


class Server:
    def __init__(self, iyi, root, cache, settings):
        self.root = root
        env = dict(os.environ, IYI_CACHE_DIR=str(cache), **settings)
        self.process = subprocess.Popen([iyi, "lsp"], cwd=root, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.last = 0
        self.order = []
        self.answers = {}
        self.verdicts = {}
        self.ended = False
        self.news = threading.Condition()
        threading.Thread(target=self.listen, daemon=True).start()
        self.ask("initialize", {"processId": None, "rootUri": root.as_uri(), "capabilities": {}})
        self.tell("initialized", {})

    def listen(self):
        while True:
            size = None
            while (line := self.process.stdout.readline().strip()):
                if line.lower().startswith(b"content-length:"):
                    size = int(line.split(b":")[1])
            if size is None:
                break
            message = json.loads(self.process.stdout.read(size))
            with self.news:
                if message.get("method") == "textDocument/publishDiagnostics":
                    self.verdicts[message["params"]["uri"]] = message["params"]
                elif "id" in message and "method" not in message:
                    self.order.append(message["id"])
                    self.answers[message["id"]] = message
                self.news.notify_all()
        with self.news:
            self.ended = True
            self.news.notify_all()

    def send(self, message):
        body = json.dumps(dict(message, jsonrpc="2.0")).encode()
        self.process.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        self.process.stdin.flush()

    def tell(self, method, params):
        self.send({"method": method, "params": params})

    def post(self, method, params):
        self.last += 1
        self.send({"id": self.last, "method": method, "params": params})
        return self.last

    def until(self, ready, what):
        with self.news:
            if not self.news.wait_for(lambda: ready() or self.ended, LIMIT) or not ready():
                raise AssertionError(f"no {what} in {LIMIT} s" if not self.ended else f"the server ended before {what}")

    def wait(self, asked):
        self.until(lambda: asked in self.answers, "answer")
        return self.answers[asked]

    def ask(self, method, params):
        return self.wait(self.post(method, params))

    # The processes that read the workspace: the server has no others.
    def workers(self):
        return children(self.process.pid)

    def memory(self):
        return resident(self.process.pid) >> 20

    def open(self, path, version=1):
        uri = (self.root / path).as_uri()
        self.tell("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "iyi", "version": version, "text": (self.root / path).read_text()}})
        self.until(lambda: uri in self.verdicts, f"verdict of {path}")

    def change(self, path, text, version):
        uri = (self.root / path).as_uri()
        self.verdicts.pop(uri, None)
        self.tell("textDocument/didChange", {"textDocument": {"uri": uri, "version": version}, "contentChanges": [{"text": text}]})
        self.until(lambda: uri in self.verdicts, f"verdict of {path}")

    # Where *name* is in the first line of a file that has *line* in it.
    def place(self, path, line, name):
        for number, text in enumerate((self.root / path).read_text().split("\n")):
            if line in text:
                return {"textDocument": {"uri": (self.root / path).as_uri()}, "position": {"line": number, "character": text.index(line) + line.index(name)}}
        raise AssertionError(f"{path} has no line with {line!r}")

    def relative(self, uri):
        return os.path.relpath(path_of(uri), self.root).replace(os.sep, "/")

    # `file:line` of every place the name is called at, the declaration's among them, but those in the library.
    def references(self, path, line, name):
        answer = self.ask("textDocument/references", dict(self.place(path, line, name), context={"includeDeclaration": True}))
        if "error" in answer:
            raise AssertionError(answer["error"]["message"])
        return sorted(f"{self.relative(one['uri'])}:{one['range']['start']['line'] + 1}" for one in answer["result"] or [])


class Session:
    def __init__(self, iyi):
        self.iyi = iyi
        self.work = pathlib.Path(tempfile.mkdtemp(prefix="lsp-workspace-")).resolve()
        self.count = 0

    def server(self, **settings):
        self.count += 1
        root = self.work / f"w{self.count}"
        shutil.copytree(HERE / "fixtures" / "lsp_workspace", root)
        return Server(self.iyi, root, self.work / "cache", settings)

    def close(self, server):
        server.process.kill()
        server.process.wait()

    def run(self, root, path):
        env = dict(os.environ, IYI_CACHE_DIR=str(self.work / "cache"))
        ended = subprocess.run([self.iyi, "run", "--no-color", path], cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        return ended.returncode, ended.stdout.decode()


def expect(what, found, wanted):
    if found != wanted:
        raise AssertionError(f"{what}: {json.dumps(found)}\n    where it is {json.dumps(wanted)}")


# Two calls each file has, whatever the others have: a macro two modules export the name of, a class instances of which are
# made in a file read later, a `case`, a def nobody calls, a file that is wrong, a program that no
# other imports.
FED = sorted(["one.iyi:4", "use/a_early.iyi:9", "use/both.iyi:12", "use/both.iyi:6", "use/both.iyi:8", "use/farm.iyi:8", "use/farm.iyi:9", "use/keys_test.iyi:7",
       "use/locks_test.iyi:7", "use/wrong.iyi:5", "use/wrong.iyi:7", "zoo/animal.iyi:14", "zoo/hay.iyi:12"])


def everywhere(session):
    server = session.server()
    try:
        expect("references of Animal#feed", server.references("zoo/animal.iyi", "def feed(food : String, times", "feed"), FED)
        expect("references of Car#feed", server.references("zoo/animal.iyi", "def feed(food : String) :", "feed"), ["use/both.iyi:6", "zoo/animal.iyi:43"])
        expect("references of speak", server.references("zoo/animal.iyi", "def speak", "speak"), ["zoo/animal.iyi:19", "zoo/animal.iyi:34"])
        expect("references of what two roots have a module of one name with", server.references("other/zoo/animal.iyi", "def feed", "feed"), ["other/use/farm.iyi:3", "other/use/farm.iyi:5", "other/zoo/animal.iyi:3"])
        expect("references of a method an import does not name", server.references("zoo/hay.iyi", "  def make_hay", "make_hay"), ["use/order.iyi:7", "zoo/hay.iyi:6"])
        expect("references of the def it does", server.references("zoo/hay.iyi", "pub def make_hay", "make_hay"), ["use/order.iyi:3", "use/order.iyi:6", "zoo/hay.iyi:11"])
        expect("references of the other root's", server.references("other/zoo/hay.iyi", "def make_hay", "make_hay"), ["other/use/stack.iyi:3", "other/use/stack.iyi:5", "other/zoo/hay.iyi:3"])
        expect("references of one program's own", server.references("two.iyi", "def helper", "helper"), ["two.iyi:1", "two.iyi:5"])
        expect("references of the other's", server.references("one.iyi", "def helper", "helper"), ["one.iyi:3", "one.iyi:7"])
    finally:
        session.close(server)


# The processes that read the workspace are stopped as soon as there are any, so nothing about time is left to the machine.
def held(session):
    server = session.server()
    try:
        server.open("two.iyi")
        place = server.place("zoo/animal.iyi", "def feed(food : String, times", "feed")
        dropped = server.post("textDocument/references", dict(place, context={"includeDeclaration": True}))
        while not server.workers() and dropped not in server.answers:
            threading.Event().wait(0.002)
        working = server.workers()
        for pid in working:
            stop(pid)
        hover = server.ask("textDocument/hover", server.place("two.iyi", "helper(\"two\")", "helper"))
        expect("a hover meanwhile", "helper" in json.dumps(hover.get("result")), True)
        server.change("two.iyi", "puts 1.nothing\n", 2)
        verdict = server.verdicts[(server.root / "two.iyi").as_uri()]["diagnostics"]
        expect("the verdict of an edit meanwhile", len(verdict), 1)
        expect("the references by then", dropped in server.answers, False)
        expect("processes at work", len(working) > 0, True)
        server.tell("$/cancelRequest", {"id": dropped})
        expect("the answer of what was cancelled", server.wait(dropped).get("error", {}).get("code"), -32800)
        server.ask("textDocument/hover", server.place("zoo/animal.iyi", "def feed", "feed"))
        for _ in range(600):
            if not server.workers():
                break
            threading.Event().wait(0.05)
        expect("the processes left of it", server.workers(), [])
        expect("references after a cancel", server.references("zoo/animal.iyi", "def feed(food : String, times", "feed"), FED)
    finally:
        session.close(server)


def stale(session):
    server = session.server()
    try:
        server.references("zoo/animal.iyi", "def feed(food : String, times", "feed")
        both = server.root / "use" / "both.iyi"
        both.write_text(both.read_text() + "Dog.new(\"h\").feed(\"h\")\n")
        expect("references after a file was written", server.references("zoo/animal.iyi", "def feed(food : String, times", "feed"), sorted(FED + ["use/both.iyi:14"]))
        text = (server.root / "one.iyi").read_text()
        server.open("one.iyi")
        server.change("one.iyi", text.replace("animal.feed(\"one\")", "animal.feed(\"one\") + animal.feed(\"1\")"), 2)
        expect("references in a buffer", server.references("zoo/animal.iyi", "def feed(food : String, times", "feed"), sorted(FED + ["one.iyi:4", "use/both.iyi:14"]))
        (server.root / "use" / "wrong.iyi").unlink()
        expect("references after a file went", server.references("zoo/animal.iyi", "def feed(food : String, times", "feed"),
               sorted([one for one in FED if "wrong" not in one] + ["one.iyi:4", "use/both.iyi:14"]))
    finally:
        session.close(server)


# A client that asks nothing for a while gets the memory of the typed programs back, first of all but the one it asked last,
# which answers the next question without a compile, then of that one too.
def rest(session):
    server = session.server(IYI_LSP_REST="1500")
    try:
        server.open("one.iyi")
        started = time.monotonic()
        server.open("use/farm.iyi")
        compiled = time.monotonic() - started
        place = server.place("use/farm.iyi", "dog.feed", "feed")
        before = server.ask("textDocument/hover", place).get("result")
        held = server.memory()
        threading.Event().wait(3)
        started = time.monotonic()
        expect("a hover after a short rest", server.ask("textDocument/hover", place).get("result"), before)
        asked = time.monotonic() - started
        expect(f"a hover after a short rest in {asked:.2f} s, a compile in {compiled:.2f} s", asked < compiled / 2, True)
        for _ in range(400):
            if server.memory() < held * 0.6:
                break
            threading.Event().wait(0.05)
        expect(f"memory given back of {held} MB, {server.memory()} left", server.memory() < held * 0.6, True)
        expect("a hover after it", server.ask("textDocument/hover", place).get("result"), before)
    finally:
        session.close(server)


# What is renamed, and the words of the refusal where that would leave a call behind.
RENAMES = [
    ("zoo/animal.iyi", "def weight=", "weight", "mass", "is called by the same name"),
    ("zoo/animal.iyi", "def feed(food : String, times", "feed", "nourish", "is called by the same name"),
    ("zoo/animal.iyi", "def speak", "speak", "talk", "writes a call of it"),
    ("zoo/animal.iyi", "def initialize", "initialize", "setup", "called by the language itself"),
    ("zoo/herd.iyi", "def each", "each", "walk", "the compiler's library"),
    ("zoo/animal.iyi", "def +", "+", "plus", "operator"),
    ("zoo/animal.iyi", "def honk", "honk", "hoot", "writes a call of it"),
    ("zoo/animal.iyi", "def move", "move", "step", None),
    ("use/a_early.iyi", "def let_out", "let_out", "free", None),
    ("one.iyi", "def helper", "helper", "assist", None),
]


def renames(session):
    for path, line, name, new, refusal in RENAMES:
        server = session.server()
        try:
            answer = server.ask("textDocument/rename", dict(server.place(path, line, name), newName=new))
            if refusal:
                expect(f"the refusal to rename {line}", refusal in answer.get("error", {}).get("message", ""), True)
                continue
            if "error" in answer:
                raise AssertionError(f"rename of {line}: {answer['error']['message']}")
            programs = ["one.iyi", "two.iyi", "use/farm.iyi", "use/both.iyi"]
            before = [session.run(server.root, program) for program in programs]
            for uri, edits in answer["result"]["changes"].items():
                file = path_of(uri)
                lines = file.read_text().split("\n")
                for edit in sorted(edits, key=lambda one: -one["range"]["start"]["character"]):
                    start, end = edit["range"]["start"], edit["range"]["end"]
                    text = lines[start["line"]]
                    lines[start["line"]] = text[:start["character"]] + edit["newText"] + text[end["character"]:]
                file.write_text("\n".join(lines))
            left = [f"{file.relative_to(server.root).as_posix()}" for file in sorted(server.root.rglob("*.iyi")) if name in file.read_text() and (path != "one.iyi" or file.name == "one.iyi")]
            expect(f"files that still say {name}", left, [])
            expect(f"what the programs say after the rename of {line}", [session.run(server.root, program) for program in programs], before)
        finally:
            session.close(server)


CHECKS = {"everywhere": everywhere, "held": held, "stale": stale, "rest": rest, "renames": renames}


def main():
    session = Session(os.path.abspath(sys.argv[1]))
    failed = 0
    try:
        for name in sys.argv[2:] or list(CHECKS):
            try:
                CHECKS[name](session)
                print(f"  {name}: as it is to be")
            except AssertionError as error:
                failed = 1
                print(f"  FAILED: {name}: {error}")
    finally:
        shutil.rmtree(session.work, ignore_errors=True)
    sys.exit(failed)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Asks two language servers the same questions and compares every answer.

    selfhost_lsp_compare.py --hosted DIR --port DIR [--files DIR] [--request NAME...] [-v]

DIR holds bin/iyi and its library (share/iyi/src). The questions are every request the server takes at every name of
every file of a workspace (bench/fixtures/lsp when none is named), then a recorded session of edits, a buffer that does
not type-check among them. An answer is compared as data: a list of places in any order and each place once, a result's
number not at all; `more` counts the completions that hold hosted's and others. Prints a row for each request, and with -v every
difference; a difference the floor (bench/selfhost_lsp.floor) does not name is an exit of 1."""
import argparse
import fnmatch
import json
import os
import pathlib
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import queue
import time
import urllib.parse

WINDOWS = os.name == "nt"
EXE = ".exe" if WINDOWS else ""
# As VS Code writes a file's URI: the drive in lower case and its colon escaped, and more letters escaped than need be.
CODE = False
# Lines end in CR LF, on the disk and in the buffers.
CRLF = False
HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, "fixtures", "lsp")
# Requests at a place, and what they take beside it.
PLACED = ["hover", "definition", "typeDefinition", "implementation", "documentHighlight", "references", "prepareRename",
          "rename", "completion", "signatureHelp", "prepareCallHierarchy", "prepareTypeHierarchy", "selectionRange"]
WHOLE = ["documentSymbol", "foldingRange", "semanticTokens/full", "documentLink", "codeLens", "formatting", "inlayHint",
         "codeAction", "diagnostic"]
NAME = re.compile(r"@{0,2}[^\W\d]\w*[?!]?")


def uri_of(path):
    """The URI an editor sends for *path*."""
    path = os.path.abspath(path).replace("\\", "/") if WINDOWS else os.path.abspath(path)
    if CODE:
        path = path[0].lower() + path[1:] if WINDOWS else path
        return "file://" + ("/" if WINDOWS else "") + urllib.parse.quote(path, safe="/")
    return pathlib.Path(path).as_uri()


def path_of(uri):
    path = urllib.parse.unquote(uri.removeprefix("file://"))
    return path[1:] if re.match(r"/[A-Za-z]:", path) else path


def spellings(root):
    """The ways an answer writes the workspace's directory, the longest first."""
    posix = root.replace("\\", "/") if WINDOWS else root
    found = {root, posix, posix[0].lower() + posix[1:], root[0].lower() + root[1:]}
    for one in (pathlib.Path(root).as_uri(), uri_of(root)):
        found.add(one.removeprefix("file://"))
    return sorted(found, key=len, reverse=True)


class Server:
    def __init__(self, binary, root, env=None):
        environ = dict(os.environ, IYI_CACHE_DIR=os.path.join(tempfile.gettempdir(), "iyi-lsp-cache"), **(env or {}))
        self.proc = subprocess.Popen([binary, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, env=environ, cwd=root)
        self.arrived = queue.Queue()
        self.early = []
        self.number = 0
        threading.Thread(target=self.listen, daemon=True).start()
        self.root = root
        self.hello = self.ask("initialize", {
            "processId": os.getpid(), "rootUri": uri_of(root),
            "capabilities": {"workspace": {"didChangeWatchedFiles": {"dynamicRegistration": True}},
                             "textDocument": {"completion": {"completionItem": {"snippetSupport": True}}}}})
        self.tell("initialized", {})

    def listen(self):
        stream = self.proc.stdout
        while True:
            length = None
            while line := stream.readline():
                line = line.strip()
                if not line:
                    break
                if line.startswith(b"Content-Length:"):
                    length = int(line[15:])
            if length is None:
                self.arrived.put(None)
                return
            self.arrived.put(json.loads(stream.read(length)))

    def send(self, message):
        body = json.dumps(message).encode()
        self.proc.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        self.proc.stdin.flush()

    def tell(self, method, params):
        self.send({"jsonrpc": "2.0", "method": method, "params": params})

    def post(self, method, params):
        self.number += 1
        self.send({"jsonrpc": "2.0", "id": self.number, "method": method, "params": params})
        return self.number

    def wait(self, wanted, seconds=180):
        for at, message in enumerate(self.early):
            if wanted(message):
                return self.early.pop(at)
        until = time.monotonic() + seconds
        while True:
            message = self.arrived.get(timeout=max(0.01, until - time.monotonic()))
            if message is None:
                raise EOFError(f"the server ended: {self.proc.wait()}")
            if wanted(message):
                return message
            self.early.append(message)

    def answer(self, number):
        reply = self.wait(lambda message: message.get("id") == number and "method" not in message)
        return {"error": reply["error"]} if "error" in reply else reply.get("result")

    def ask(self, method, params):
        return self.answer(self.post(method, params))

    def verdict(self, uri, version):
        told = self.wait(lambda message: message.get("method") == "textDocument/publishDiagnostics"
                         and message["params"]["uri"] == uri and message["params"].get("version") == version)
        return told["params"]["diagnostics"]

    def open(self, uri, text, version=1):
        self.tell("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "iyi", "version": version, "text": text}})
        return self.verdict(uri, version)

    def change(self, uri, text, version):
        self.tell("textDocument/didChange", {"textDocument": {"uri": uri, "version": version}, "contentChanges": [{"text": text}]})
        return self.verdict(uri, version)

    def close(self):
        self.ask("shutdown", None)
        self.tell("exit", None)
        return self.proc.wait(30)


def plain(answer, root):
    """*answer* as data two servers can be compared by."""
    return shaped(json.loads(LIBRARY.sub("/LIBRARY/", json.dumps(answer))), spellings(root))


# Each server reads the library beside its own executable.
TEMPORARY = re.compile(r"__temp_\d+")
LIBRARY = re.compile(r"(?:/?[A-Za-z](?::|%3A))?[\\/]+[^\" :]*[\\/]+share[\\/]+iyi[\\/]+src[\\/]+")


# The answers that point at the name of a def or of its call.
NAMED = ("references", "rename", "documentHighlight", "prepareCallHierarchy", "callHierarchy/incomingCalls", "callHierarchy/outgoingCalls")


def shaped(answer, root):
    if isinstance(answer, dict):
        kept = {}
        for key, value in answer.items():
            if key in ("resultId", "data") and key != "error" and not isinstance(value, list):
                continue
            kept[rooted(key, root)] = shaped(value, root)
        if "error" in kept:
            return {"error": kept["error"].get("code"), "message": kept["error"].get("message")}
        return kept
    if isinstance(answer, list):
        items = [shaped(item, root) for item in answer]
        if items and isinstance(items[0], dict):
            seen = {json.dumps(item, sort_keys=True, ensure_ascii=False): item for item in items}
            return [seen[key] for key in sorted(seen)]
        return items
    if isinstance(answer, str):
        return TEMPORARY.sub("__temp_", rooted(answer, root))
    return answer


def rooted(text, roots):
    for one in roots:
        text = text.replace(one, "ROOT")
    return text


def utf16(text, start, end):
    return text.encode("utf-16-le")[start * 2:end * 2].decode("utf-16-le", "ignore")


def at_names(answer, path):
    """Hosted's *answer* about a file with a def it shows at the `def` keyword shown at the name it has there, and a setter's name at
    a call without the `=` it is not written with: hosted takes the def that fills a default in, or a splat, as written at
    the keyword, and its rename writes there."""
    if isinstance(answer, list):
        return [at_names(item, path) for item in answer]
    if not isinstance(answer, dict):
        return answer
    path = answer.get("uri", path)
    kept = {key: at_names(value, key if key.startswith("file:") else path) for key, value in answer.items()}
    key = "selectionRange" if "selectionRange" in kept else "range"
    if path and isinstance(kept.get(key), dict) and kept[key]["start"]["line"] == kept[key]["end"]["line"]:
        with open(path_of(path) if path.startswith("file:") else path, encoding="utf-8") as source:
            line = (source.read().split("\n") + [""] * (kept[key]["start"]["line"] + 1))[kept[key]["start"]["line"]]
        start, end = kept[key]["start"]["character"], kept[key]["end"]["character"]
        met = re.match(r"def (self\.)?(?=\w)", utf16(line, start, len(line) * 2))
        if met and utf16(line, start + met.end(), len(line) * 2).startswith(kept.get("name", "")):
            start, end = start + met.end(), end + met.end()
        if re.fullmatch(r"\w+[ =]", utf16(line, start, end)) and re.match(r" ?=", utf16(line, end - 1, len(line) * 2)):
            end -= 1
        kept[key] = {"start": {"line": kept[key]["start"]["line"], "character": start}, "end": {"line": kept[key]["end"]["line"], "character": end}}
    return kept


def places(text):
    """The start of every name, and the end of some: where a person's cursor is."""
    found = []
    for line, content in enumerate(text.split("\n")):
        for met in NAME.finditer(content):
            found.append((line, len(content[:met.start()].encode("utf-16-le")) // 2, len(content[:met.end()].encode("utf-16-le")) // 2))
    return found


def params(request, uri, line, start, end, text):
    placed = {"textDocument": {"uri": uri}, "position": {"line": line, "character": start}}
    if request == "references":
        placed["context"] = {"includeDeclaration": True}
    elif request == "rename":
        placed["newName"] = "renamed"
    elif request in ("completion", "signatureHelp"):
        placed["position"]["character"] = end + (1 if request == "signatureHelp" else 0)
    elif request == "selectionRange":
        placed = {"textDocument": {"uri": uri}, "positions": [placed["position"]]}
    return placed


def whole(request, uri, text):
    lines = text.count("\n") + 1
    everything = {"start": {"line": 0, "character": 0}, "end": {"line": lines, "character": 0}}
    asked = {"textDocument": {"uri": uri}}
    if request in ("inlayHint", "codeAction"):
        asked["range"] = everything
    if request == "codeAction":
        asked["context"] = {"diagnostics": []}
    if request == "formatting":
        asked["options"] = {"tabSize": 2, "insertSpaces": True}
    return asked


def ranges(selection):
    found = []
    while selection:
        found.append(selection["range"])
        selection = selection.get("parent")
    return found


def offers_more(request, hosted, port):
    """Whether the port says all hosted does and more: hosted offers no name of the module where nothing has a type, and
    leaves out the declaration of a def with a block and the place of a `{% for %}`; where it says nothing of a place, it did
    not find the program's type for it; and it misses the calls in what is typed as something else than is written: a
    `case`, an `||`, an interpolation, a list, what a macro is called with."""
    if request in ("hover", "definition", "typeDefinition", "prepareRename", "prepareCallHierarchy"):
        return hosted is None
    if request == "completion":
        hosted, port = (hosted or {}).get("items"), (port or {}).get("items")
    elif request == "rename":
        # Hosted's worker is replaced as its memory grows, and the last program of a buffer another file broke goes with it.
        if "nothing renameable" in str(hosted.get("message")):
            return True
        hosted, port = [[(file, edit) for file, edits in one.get("changes", {}).items() for edit in edits] for one in (hosted, port)]
        return bool(hosted) and all(item in port for item in hosted)
    elif request == "selectionRange":
        hosted, port = ranges(hosted[0]), ranges(port[0])
    elif request == "callHierarchy/incomingCalls":
        hosted, port = [[(one["from"], place) for one in calls or [] for place in one["fromRanges"]] for calls in (hosted, port)]
    elif request not in ("references", "documentHighlight", "callHierarchy/outgoingCalls"):
        return False
    return bool(port) and all(item in port for item in hosted or [])


class Report:
    def __init__(self, root):
        self.root, self.rows, self.differences = root, {}, []

    def met(self, request, name, hosted, port, times):
        named = request in NAMED and hosted and "error" not in hosted
        one, other = plain(at_names(hosted, os.path.join(self.root, name.split(":")[0])) if named else hosted, self.root), plain(port, self.root)
        row = self.rows.setdefault(request, {"asked": 0, "more": 0, "differ": 0, "hosted": [], "port": []})
        row["asked"] += 1
        row["hosted"].append(times[0])
        row["port"].append(times[1])
        if one != other and offers_more(request, one, other):
            row["more"] += 1
        elif one != other:
            row["differ"] += 1
            self.differences.append((request, name, one, other))


def both(servers, request, asked):
    answers, times = [], []
    for server in servers:
        began = time.monotonic()
        answers.append(server.ask(request, asked))
        times.append((time.monotonic() - began) * 1000)
    return answers, times


def sweep(servers, report, root, files, wanted):
    for name in files:
        with open(os.path.join(root, name), encoding="utf-8", newline="") as source:
            text = source.read()
        uri = uri_of(os.path.join(root, name))
        opened, times = [], []
        for server in servers:
            began = time.monotonic()
            opened.append(server.open(uri, text))
            times.append((time.monotonic() - began) * 1000)
        report.met("didOpen", name, *opened, times)
        for request in WHOLE:
            if not wanted or request in wanted:
                answers, times = both(servers, "textDocument/" + request, whole(request, uri, text))
                report.met(request, name, *answers, times)
        for line, start, end in places(text):
            for request in PLACED:
                if wanted and request not in wanted:
                    continue
                answers, times = both(servers, "textDocument/" + request, params(request, uri, line, start, end, text))
                report.met(request, f"{name}:{line + 1}:{start + 1}", *answers, times)
                if request in ("prepareCallHierarchy", "prepareTypeHierarchy") and all(isinstance(one, list) for one in answers):
                    kinds = ["callHierarchy/incomingCalls", "callHierarchy/outgoingCalls"] if "Call" in request else ["typeHierarchy/supertypes", "typeHierarchy/subtypes"]
                    for kind in kinds:
                        related, times = [], []
                        for server, items in zip(servers, answers):
                            began = time.monotonic()
                            related.append(server.ask(kind, {"item": items[0]}))
                            times.append((time.monotonic() - began) * 1000)
                        report.met(kind, f"{name}:{line + 1}:{start + 1}", *related, times)
        for server in servers:
            server.tell("textDocument/didClose", {"textDocument": {"uri": uri}})
    if not wanted or "workspace/symbol" in wanted:
        for query in ("", "ar", "Sq"):
            answers, times = both(servers, "workspace/symbol", {"query": query})
            report.met("workspace/symbol", query, *answers, times)
    if not wanted or "workspace/diagnostic" in wanted:
        answers, times = both(servers, "workspace/diagnostic", {"previousResultIds": []})
        report.met("workspace/diagnostic", "", *answers, times)


def texts(servers, report, files):
    """What is answered off a file's text alone, of files the servers are not told are open: nothing is compiled."""
    for path in files:
        with open(path, encoding="utf-8", errors="replace") as source:
            text = source.read()
        uri = uri_of(path)
        for request in ("documentSymbol", "foldingRange", "semanticTokens/full", "codeLens", "formatting"):
            answers, times = both(servers, "textDocument/" + request, whole(request, uri, text))
            report.met(request, path, *answers, times)
        asked = dict(whole("codeAction", uri, text), context={"diagnostics": [], "only": ["source.organizeImports"]})
        answers, times = both(servers, "textDocument/codeAction", asked)
        report.met("codeAction", path, *answers, times)
        found = places(text)
        for line, start, _ in found[::max(1, len(found) // 60)]:
            asked = {"textDocument": {"uri": uri}, "positions": [{"line": line, "character": start}]}
            answers, times = both(servers, "textDocument/selectionRange", asked)
            report.met("selectionRange", f"{path}:{line + 1}:{start + 1}", *answers, times)


def session(servers, report, root, path):
    """A session file: JSON lines, each a step: `open`, `text` (the buffer from here on), `edit` ([from, to] in the buffer),
    `ask` (a request at a `mark` of the buffer)."""
    texts, versions = {}, {}
    name = os.path.basename(path)
    with open(path, encoding="utf-8") as source:
        steps = [json.loads(line) for line in source if line.strip()]
    if CRLF:
        for step in steps:
            for key in ("text", "mark"):
                if key in step:
                    step[key] = step[key].replace("\n", "\r\n")
            if "edit" in step:
                step["edit"] = [text.replace("\n", "\r\n") for text in step["edit"]]
    for number, step in enumerate(steps, 1):
        label = f"{name}:{number}"
        if "ask" in step:
            file = step["file"]
            uri = uri_of(os.path.join(root, file))
            text = texts[file]
            at = text.index(step["mark"]) + step.get("after", 0)
            before = text[:at]
            line = before.count("\n")
            character = len(before[before.rfind("\n") + 1:].encode("utf-16-le")) // 2
            asked = params(step["ask"], uri, line, character, character - (1 if step["ask"] == "signatureHelp" else 0), text) \
                if step["ask"] in PLACED else whole(step["ask"], uri, text)
            if "name" in step:
                asked["newName"] = step["name"]
            answers, times = both(servers, "textDocument/" + step["ask"], asked)
            report.met(step["ask"], label, *answers, times)
            continue
        file = step.get("open") or step["file"]
        uri = uri_of(os.path.join(root, file))
        if "open" in step:
            with open(os.path.join(root, file), encoding="utf-8", newline="") as source:
                texts[file] = step.get("text") or source.read()
        else:
            assert step["edit"][0] in texts[file], (label, step["edit"][0])
            texts[file] = texts[file].replace(step["edit"][0], step["edit"][1], 1)
        versions[file] = versions.get(file, 0) + 1
        told, times = [], []
        for server in servers:
            began = time.monotonic()
            told.append((server.open if "open" in step else server.change)(uri, texts[file], versions[file]))
            times.append((time.monotonic() - began) * 1000)
        report.met("didOpen" if "open" in step else "didChange", label, *told, times)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--hosted", required=True)
    parser.add_argument("--port", required=True)
    parser.add_argument("--files", default=FIXTURES)
    parser.add_argument("--only", action="append", help="the files of the workspace to sweep")
    parser.add_argument("--request", action="append", help="the requests to sweep with")
    parser.add_argument("--texts", nargs="+", help="ask what needs no compile of these files, and nothing else")
    parser.add_argument("--no-sweep", action="store_true")
    parser.add_argument("--no-sessions", action="store_true")
    parser.add_argument("--floor", default=os.path.join(HERE, "selfhost_lsp.floor"))
    parser.add_argument("-v", action="store_true")
    parser.add_argument("--code", action="store_true", help="write every URI as VS Code does")
    parser.add_argument("--crlf", action="store_true", help="end every line in CR LF")
    parser.add_argument("--root", default="ws", help="the name of the workspace's directory")
    chosen = parser.parse_args()
    global CODE, CRLF
    CODE, CRLF = chosen.code, chosen.crlf
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    # A file Windows still holds is left. Only Python 3.10 and later can be told so, and a Mac's own is 3.9.
    leftovers = {"ignore_cleanup_errors": True} if sys.platform == "win32" else {}
    with tempfile.TemporaryDirectory(prefix="iyi-lsp-", **leftovers) as scratch:
        root = os.path.join(os.path.realpath(scratch), chosen.root)
        shutil.copytree(chosen.files, root)
        if CRLF:
            for at, _, names in os.walk(root):
                for name in names:
                    path = os.path.join(at, name)
                    with open(path, "rb") as source:
                        data = source.read()
                    if name.endswith(".iyi"):
                        with open(path, "wb") as out:
                            out.write(data.replace(b"\n", b"\r\n"))
        files = sorted(os.path.relpath(os.path.join(at, name), root).replace(os.sep, "/") for at, _, names in os.walk(root) for name in names if name.endswith(".iyi"))
        sessions = sorted(os.path.join(root, name) for name in os.listdir(root) if name.endswith(".session"))
        report = Report(root)
        binaries = [os.path.join(os.path.abspath(one), "bin", "iyi" + EXE) for one in (chosen.hosted, chosen.port)]
        servers = [Server(binary, root) for binary in binaries]
        report.met("initialize", "", servers[0].hello, servers[1].hello, [0, 0])
        if chosen.texts:
            texts(servers, report, chosen.texts)
        elif not chosen.no_sweep:
            sweep(servers, report, root, [name for name in files if not chosen.only or name in chosen.only], chosen.request)
        codes = [server.close() for server in servers]
        report.met("exit", "", *codes, [0, 0])
        if not chosen.no_sessions and not chosen.texts:
            for path in sessions:
                servers = [Server(binary, root) for binary in binaries]
                session(servers, report, root, path)
                for server in servers:
                    server.close()
    known = []
    if os.path.exists(chosen.floor):
        with open(chosen.floor, encoding="utf-8") as floor:
            known = [line.strip() for line in floor if line.strip() and not line.startswith("#")]
    print(f"{'request':30}{'asked':>7}{'same':>7}{'more':>6}{'differ':>8}{'hosted ms':>11}{'port ms':>9}")
    for request, row in report.rows.items():
        print(f"{request:30}{row['asked']:7}{row['asked'] - row['more'] - row['differ']:7}{row['more']:6}{row['differ']:8}"
              f"{statistics.median(row['hosted']):11.0f}{statistics.median(row['port']):9.0f}")
    fresh = [entry for entry in report.differences if not any(fnmatch.fnmatchcase(f"{entry[0]} {entry[1]}", line) for line in known)]
    for request, name, one, other in (report.differences if chosen.v else fresh):
        print(f"\n{request} {name}")
        print("  hosted", json.dumps(one, ensure_ascii=False)[:1500])
        print("  port  ", json.dumps(other, ensure_ascii=False)[:1500])
    if fresh:
        print(f"\n{len(fresh)} answers differ that {os.path.basename(chosen.floor)} does not name")
    stale = []
    if chosen.files == FIXTURES and not (chosen.only or chosen.request or chosen.texts or chosen.no_sweep or chosen.no_sessions):
        stale = [line for line in known if not any(fnmatch.fnmatchcase(f"{entry[0]} {entry[1]}", line) for entry in report.differences)]
    for line in stale:
        print(f"the floor names what is the same: {line}")
    return 1 if fresh or stale else 0


if __name__ == "__main__":
    sys.exit(main())

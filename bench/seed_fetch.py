#!/usr/bin/env python3
"""Fetch a fixed-point seed from this repository's workflow artifacts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
from urllib import error, parse, request
import zipfile
import zlib

WORKFLOW = ".github/workflows/iyi.yml"
USER_AGENT = "iyi-selfbuilt-seed-fetch"


class FetchError(Exception):
    pass


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def repository():
    name = os.environ.get("GITHUB_REPOSITORY")
    if name:
        return name
    try:
        remote = subprocess.check_output(
            ["git", "config", "--get", "remote.origin.url"], text=True, stderr=subprocess.DEVNULL
        ).strip()
    except (OSError, subprocess.CalledProcessError) as exc:
        raise FetchError("pass --repo or set GITHUB_REPOSITORY") from exc
    match = re.search(r"[:/]([^/:]+)/([^/]+?)(?:\.git)?/?$", remote)
    if not match:
        raise FetchError("cannot determine the repository from origin; pass --repo")
    return f"{match.group(1)}/{match.group(2)}"


def api_json(url, headers):
    try:
        with request.urlopen(request.Request(url, headers=headers), timeout=30) as response:
            return json.load(response)
    except (OSError, ValueError) as exc:
        raise FetchError(f"API request failed: {exc}") from exc


def checked_run(run, repo, expected_id=None):
    if not isinstance(run, dict):
        raise FetchError("workflow run is not an object")
    fields = ("path", "status", "event", "head_branch", "head_sha", "created_at")
    if any(not isinstance(run.get(field), str) or not run[field] for field in fields):
        raise FetchError("workflow run is missing required fields")
    run_id = run.get("id")
    if not isinstance(run_id, int) or isinstance(run_id, bool) or run_id <= 0:
        raise FetchError("workflow run has an invalid id")
    if expected_id is not None and str(run_id) != expected_id:
        raise FetchError("workflow run id does not match the requested run")
    if run["path"] != WORKFLOW or not isinstance(run.get("repository"), dict) or run["repository"].get("full_name") != repo:
        raise FetchError("workflow run is not from the requested repository and workflow")
    return run


def artifacts_for_run(api_base, repo, run_id, wanted, headers):
    page = 1
    found = []
    while True:
        query = parse.urlencode({"name": wanted, "per_page": 100, "page": page})
        data = api_json(f"{api_base}/repos/{repo}/actions/runs/{run_id}/artifacts?{query}", headers)
        if not isinstance(data, dict) or not isinstance(data.get("artifacts"), list):
            raise FetchError("artifact list has an invalid response")
        total = data.get("total_count")
        if not isinstance(total, int) or isinstance(total, bool) or total < 0:
            raise FetchError("artifact list is missing its total count")
        artifacts = data["artifacts"]
        if len(artifacts) < min(100, max(0, total - (page - 1) * 100)):
            raise FetchError("artifact list ended before its total count")
        for artifact in artifacts:
            if not isinstance(artifact, dict):
                raise FetchError("artifact list contains a non-object")
            if artifact.get("name") != wanted:
                continue
            if not isinstance(artifact.get("expired"), bool):
                raise FetchError(f"artifact {wanted} has no expiration state")
            if not artifact["expired"]:
                found.append(artifact)
        if page * 100 >= total:
            break
        page += 1
    if len(found) > 1:
        raise FetchError(f"multiple non-expired artifacts named {wanted} in run {run_id}")
    return found[0] if found else None


def named_runs(text):
    """The ids of *text*, `ID` or `ID,ID`: one run need not have built the seed of every host."""
    ids = text.split(",") if text else []
    if any(not one.isascii() or not one.isdigit() or int(one) <= 0 for one in ids):
        raise FetchError("run must be a positive numeric id, or several with commas between them")
    return ids


def choose_seed(api_base, repo, run_ids, wanted, headers):
    if run_ids:
        # Every run named is checked, one behind the seed's own too: a wrong id is told before the day its seed is wanted.
        runs = [checked_run(api_json(f"{api_base}/repos/{repo}/actions/runs/{run_id}", headers), repo, run_id) for run_id in run_ids]
        for run in runs:
            if run["status"] != "completed":
                raise FetchError(f"run {run['id']} is not completed")
        for run in runs:
            artifact = artifacts_for_run(api_base, repo, run["id"], wanted, headers)
            if artifact:
                return run, artifact
        return None

    query = parse.urlencode({"branch": "master", "status": "completed", "per_page": 50})
    data = api_json(f"{api_base}/repos/{repo}/actions/workflows/iyi.yml/runs?{query}", headers)
    if not isinstance(data, dict) or not isinstance(data.get("workflow_runs"), list):
        raise FetchError("workflow runs list has an invalid response")
    total = data.get("total_count")
    if not isinstance(total, int) or isinstance(total, bool) or total < 0:
        raise FetchError("workflow runs list is missing its total count")
    if len(data["workflow_runs"]) < min(total, 50):
        raise FetchError("workflow runs list ended before its total count")
    for candidate in data["workflow_runs"][:50]:
        run = checked_run(candidate, repo)
        if run["status"] != "completed" or run["head_branch"] not in ("master", "refs/heads/master"):
            continue
        if run["event"] not in ("push", "schedule", "workflow_dispatch"):
            continue
        artifact = artifacts_for_run(api_base, repo, run["id"], wanted, headers)
        if artifact:
            return run, artifact
    return None


def download(api_base, repo, artifact, headers, destination):
    artifact_id = artifact.get("id")
    if not isinstance(artifact_id, int) or isinstance(artifact_id, bool) or artifact_id <= 0:
        raise FetchError("artifact has an invalid id")
    digest = artifact.get("digest")
    if not isinstance(digest, str) or not re.fullmatch(r"sha256:[0-9a-fA-F]{64}", digest):
        raise FetchError("artifact has no valid sha256 digest")
    expected = digest.split(":", 1)[1].lower()
    url = f"{api_base}/repos/{repo}/actions/artifacts/{artifact_id}/zip"
    opener = request.build_opener(NoRedirect())
    try:
        try:
            response = opener.open(request.Request(url, headers=headers), timeout=30)
        except error.HTTPError as exc:
            if exc.code not in (301, 302, 303, 307, 308):
                raise
            location = exc.headers.get("Location")
            if not location:
                raise FetchError("artifact download redirected without a location") from exc
            blob_url = parse.urljoin(url, location)
            if parse.urlsplit(blob_url).scheme not in ("http", "https"):
                raise FetchError("artifact download redirected to an unsupported scheme")
            response = request.urlopen(request.Request(blob_url, headers={"User-Agent": USER_AGENT}), timeout=30)
        actual = hashlib.sha256()
        with response:
            for chunk in iter(lambda: response.read(1024 * 1024), b""):
                actual.update(chunk)
                destination.write(chunk)
    except OSError as exc:
        raise FetchError(f"artifact download failed: {exc}") from exc
    if actual.hexdigest() != expected:
        raise FetchError(f"artifact digest mismatch (expected {expected}, got {actual.hexdigest()})")
    destination.seek(0)


def unpack_seed(archive, host, output, run):
    try:
        with zipfile.ZipFile(archive) as zipped:
            entries = zipped.infolist()
            selected = {}
            for name in ("iyi-compile-native", "seed.json"):
                matches = [entry for entry in entries if entry.filename == name and not entry.is_dir()]
                if len(matches) != 1:
                    raise FetchError(f"artifact must contain exactly one {name}")
                selected[name] = matches[0]
            with zipped.open(selected["seed.json"]) as source:
                metadata_bytes = source.read()
            metadata = json.loads(metadata_bytes)
            if not isinstance(metadata, dict) or metadata.get("host") != host:
                raise FetchError("seed metadata host does not match the requested host")
            expected = metadata.get("sha256")
            if not isinstance(expected, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", expected):
                raise FetchError("seed metadata has no valid sha256")
            if metadata.get("run_id") != str(run["id"]):
                raise FetchError("seed metadata names another run")
            if metadata.get("commit") != run["head_sha"]:
                raise FetchError("seed metadata does not match the run's commit")
            output.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=output) as temporary:
                binary = Path(temporary) / "iyi-compile-native"
                actual = hashlib.sha256()
                with zipped.open(selected["iyi-compile-native"]) as source, binary.open("wb") as target:
                    for chunk in iter(lambda: source.read(1024 * 1024), b""):
                        actual.update(chunk)
                        target.write(chunk)
                if actual.hexdigest() != expected.lower():
                    raise FetchError(f"seed digest mismatch (expected {expected.lower()}, got {actual.hexdigest()})")
                binary.chmod(stat.S_IMODE(binary.stat().st_mode) | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
                metadata_file = Path(temporary) / "seed.json"
                metadata_file.write_bytes(metadata_bytes)
                os.replace(binary, output / "iyi-compile-native")
                os.replace(metadata_file, output / "seed.json")
            return actual.hexdigest()
    except (OSError, ValueError, zipfile.BadZipFile, RuntimeError, EOFError, zlib.error) as exc:
        raise FetchError(f"invalid seed artifact: {exc}") from exc


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--repo")
    parser.add_argument("--run", default=os.environ.get("IYI_SEED_RUN", ""),
                        help="the run to take the seed from, or several with commas: the first that has this host's")
    args = parser.parse_args()
    try:
        repo = args.repo or repository()
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
            raise FetchError("repository must be owner/name")
        if not re.fullmatch(r"[A-Za-z0-9_.-]+", args.host):
            raise FetchError("host is not a valid artifact suffix")
        run_ids = named_runs(args.run)
        api_base = os.environ.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
        parsed = parse.urlsplit(api_base)
        if parsed.scheme not in ("http", "https") or not parsed.netloc or parsed.username or parsed.password:
            raise FetchError("GITHUB_API_URL must be an HTTP or HTTPS API base")
        token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
        headers = {"Accept": "application/vnd.github+json", "User-Agent": USER_AGENT}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        wanted = f"iyi-seed-{args.host}"
        selection = choose_seed(api_base, repo, run_ids, wanted, headers)
        if selection is None:
            if args.run:
                print(f"NO SEED: no completed run of {args.run} in {repo} has a non-expired artifact {wanted}.")
            else:
                print(f"NO SEED: no completed master run of {WORKFLOW} in {repo} among the newest 50 has a non-expired artifact {wanted}. A full run on master makes one; or name a run with IYI_SEED_RUN.")
            return 1
        run, artifact = selection
        with tempfile.TemporaryFile() as archive:
            download(api_base, repo, artifact, headers, archive)
            sha256 = unpack_seed(archive, args.host, args.out, run)
        print(f"seed: {wanted} from run {run['id']} ({run['event']} on {run['head_branch']} at {run['head_sha']}, {run['created_at']}), sha256 {sha256}")
        return 0
    except FetchError as exc:
        print(f"seed_fetch: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())

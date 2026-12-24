#!/usr/bin/env python3
"""Stage verified GitHub release bytes; this program never writes a registry."""
import argparse
import datetime as dt
import hashlib
import json
from pathlib import Path
import re
import subprocess

TAG = re.compile(r"(?:server-)?v[0-9]+\.[0-9]+\.[0-9]+")
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
SHA = re.compile(r"sha256:[a-f0-9]{64}")
NATIVE = tuple(f"p2wlan-server-linux-{arch}.tar.gz" for arch in ("amd64", "arm64"))
SOURCE = "p2wlan-server-source.tar.gz"
IMAGE = ("p2wlan-server-docker.tar.gz", "SERVER-IMAGE.json")
SERVER_GROUPS = tuple({n, n + ".sha256"} for n in (*NATIVE, SOURCE))
SERVER_REQUIRED = set().union(*SERVER_GROUPS)
SERVER_IMAGE = {n + suffix for n in IMAGE for suffix in ("", ".sha256")}
MAX_ASSET = 512 * 1024 * 1024
MAX_RELEASE = 4 * 1024 * 1024 * 1024


def run(*args):
    return subprocess.check_output(args, timeout=360, text=True)


def api(repo, path):
    return json.loads(run("gh", "api", f"repos/{repo}/releases{path}"))


def normalize(release):
    if (release.get("draft") is not False or release.get("prerelease") is not False
            or not TAG.fullmatch(release.get("tag_name", ""))):
        return None
    stamp = dt.datetime.fromisoformat(release["published_at"].replace("Z", "+00:00"))
    if stamp.tzinfo is None:
        raise ValueError("publication timestamp has no timezone")
    # Never accept duplicate names, unverified acknowledgements or unsafe paths.
    assets, names = [], set()
    for raw in release["assets"]:
        name = raw["name"]
        if not NAME.fullmatch(name) or name in names:
            raise ValueError("unsafe or duplicate asset name")
        names.add(name)
        digest, size = raw.get("digest") or "", raw.get("size")
        if (raw["state"] == "uploaded" and SHA.fullmatch(digest)
                and type(size) is int and 0 < size <= MAX_ASSET):
            assets.append({"name": name, "state": "uploaded", "digest": digest, "size": size})
    valid = {a["name"] for a in assets}
    if release["tag_name"].startswith("server-"):
        eligible = set().union(*(group for group in (*SERVER_GROUPS, SERVER_IMAGE) if group <= valid))
        if not eligible:
            return None
        assets = [a for a in assets if a["name"] in eligible]
    elif "RELEASE-MANIFEST.json" not in valid or valid != names:
        return None
    if not assets or sum(a["size"] for a in assets) > MAX_RELEASE:
        return None
    return {"tag_name": release["tag_name"], "draft": False, "prerelease": False,
            "published_at": stamp.isoformat(), "assets": sorted(assets, key=lambda a: a["name"])}


def catalog(repo):
    entries = {}
    for page in range(1, 6):
        data = api(repo, f"?per_page=20&page={page}")
        for release in data:
            item = normalize(release)
            if item is not None:
                entries.setdefault(item["tag_name"], item)
        if len(data) < 20:
            break
    return compact_catalog(repo, entries.values())


def compact_catalog(repo, entries):
    # Keep each product/method's five newest entries independently. Compare
    # dates, not lexically ordered version numbers.
    ordered = sorted(entries, key=lambda x: dt.datetime.fromisoformat(x["published_at"]),
                     reverse=True)
    server = [x for x in ordered if x["tag_name"].startswith("server-")]
    client = [x for x in ordered if not x["tag_name"].startswith("server-")]
    selected = set()
    for group in (*SERVER_GROUPS, SERVER_IMAGE):
        eligible = [x for x in server if group <= {a["name"] for a in x["assets"]}]
        selected.update(x["tag_name"] for x in eligible[:5])
    return {"schema": 1, "repository": repo,
            "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
            "releases": [x for x in server if x["tag_name"] in selected] + client[:5]}


def verify_asset(directory, asset):
    file = directory / asset["name"]
    if file.is_symlink() or not file.is_file() or file.stat().st_size != asset["size"]:
        raise ValueError("missing or wrong-sized release asset: " + asset["name"])
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if "sha256:" + digest.hexdigest() != asset["digest"]:
        raise ValueError("GitHub asset digest mismatch: " + asset["name"])


def verify_pairs(directory, release):
    for asset in release["assets"]:
        if asset["name"].endswith(".sha256"):
            target = asset["name"][:-7]
            digest = next((x["digest"][7:] for x in release["assets"] if x["name"] == target), None)
            if digest is None or not re.fullmatch(
                re.escape(digest) + r" [ *]" + re.escape(target) + r"\s*",
                (directory / asset["name"]).read_text().strip(),
            ):
                raise ValueError("package checksum mismatch: " + asset["name"])


def stage(repo, version, out, bootstrap_commit=None):
    release = normalize(api(repo, "/tags/" + version))
    if release is None or release["tag_name"] != version:
        raise ValueError("release is not a complete stable release with trustworthy asset digest metadata")
    directory = out / "releases" / "download" / version
    directory.mkdir(parents=True, exist_ok=False)
    args = ["gh", "release", "download", version, "--repo", repo, "--dir", str(directory)]
    for asset in release["assets"]:
        args.extend(("--pattern", asset["name"]))
    run(*args)
    if {p.name for p in directory.iterdir()} != {a["name"] for a in release["assets"]}:
        raise ValueError("unexpected release download files")
    for asset in release["assets"]:
        verify_asset(directory, asset)
    verify_pairs(directory, release)
    if normalize(api(repo, "/tags/" + version)) != release:
        raise ValueError("origin release changed during staging")
    # Write the compact canonical index only after successful selected asset verification.
    # The catalog may advertise additional GitHub assets that have not been mirrored.
    listing = catalog(repo)
    if bootstrap_commit is not None:
        if not re.fullmatch(r"[a-f0-9]{40}", bootstrap_commit):
            raise ValueError("fixed bootstrap source commit required")
        if run("git", "rev-parse", "HEAD").strip() != bootstrap_commit:
            raise ValueError("bootstrap source commit differs from checkout")
        content = subprocess.check_output(
            ["git", "show", bootstrap_commit + ":scripts/bootstrap-server.sh"], timeout=10)
        key = f"bootstrap/{bootstrap_commit}/bootstrap-server.sh"
        path = out / key
        path.parent.mkdir(parents=True)
        path.write_bytes(content)
        listing["bootstrap"] = {"source_sha": bootstrap_commit, "path": key,
                                "size": len(content), "digest": "sha256:" + hashlib.sha256(content).hexdigest()}
    (out / "distribution-index.json").write_text(json.dumps(listing, separators=(",", ":")) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--bootstrap-commit")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repo) or not TAG.fullmatch(args.version):
        parser.error("fixed stable version and OWNER/REPO required")
    if args.output.exists():
        parser.error("output must not exist")
    stage(args.repo, args.version, args.output, args.bootstrap_commit)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Refresh only trusted catalog metadata, never the large mirrored release assets."""
import argparse
import json
import os
from pathlib import Path
import re
import tempfile

from prepare_distribution import TAG, api, compact_catalog, normalize, run, verify_asset, verify_pairs
from sign_distribution_index import ENVELOPE_NAME, MAX_ENVELOPE, PUBLIC, verify_envelope


def prior_index(repo, public, initial):
    release = api(repo, "/tags/distribution-index-v1")
    if release.get("draft") is not False or release.get("prerelease") is not False:
        raise ValueError("canonical distribution release is not published")
    matches = [a for a in release["assets"] if a["name"] == ENVELOPE_NAME]
    if not matches:
        if initial:
            return None
        raise ValueError("signed canonical envelope missing; manually seed first")
    if len(matches) != 1 or matches[0]["state"] != "uploaded":
        raise ValueError("ambiguous or incomplete canonical envelope")
    asset = matches[0]
    if type(asset.get("size")) is not int or not 0 < asset["size"] <= MAX_ENVELOPE:
        raise ValueError("canonical envelope size out of bounds")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        run("gh", "release", "download", "distribution-index-v1", "--repo", repo, "--pattern", ENVELOPE_NAME, "--dir", tmp)
        verify_asset(root, asset)
        return verify_envelope((root / ENVELOPE_NAME).read_bytes(), repo, public, historical=True)


def identity_map(release):
    return {a["name"]: (a["digest"], a["size"]) for a in release["assets"]}


def check_continuity(previous, fresh):
    old = {release["tag_name"]: release for release in previous["releases"]}
    for release in fresh["releases"]:
        prior = old.get(release["tag_name"])
        if prior is None:
            continue
        identities = identity_map(release)
        for name, expected in identity_map(prior).items():
            if identities.get(name) != expected:
                raise ValueError("retained release asset changed or disappeared: " + release["tag_name"] + "/" + name)



def mirrored_catalog(repo, previous, selected):
    """Carry forward only witnessed mirror assets, not GitHub-only discoveries."""
    retained = {}
    old = [] if previous is None else previous["releases"]
    if not isinstance(old, list) or len(old) > 25:
        raise ValueError("previous mirror catalog exceeds retention cap")
    for release in old:
        tag = release["tag_name"]
        if not TAG.fullmatch(tag) or tag in retained:
            raise ValueError("invalid or duplicate prior mirrored release")
        # The selected tag was independently rechecked against staged bytes;
        # all others use one bounded exact GitHub metadata request each.
        current = selected if selected is not None and tag == selected["tag_name"] else normalize(api(repo, "/tags/" + tag))
        if current is None or current["tag_name"] != tag:
            raise ValueError("previous mirrored release unavailable: " + tag)
        check_continuity({"releases": [release]}, {"releases": [current]})
        # A new asset or variant on the same tag is not mirrored merely because
        # GitHub now reports it. Preserve prior metadata until explicit sync.
        retained[tag] = release
    if selected is not None:
        retained[selected["tag_name"]] = selected
    if not retained:
        raise ValueError("no verified mirrored releases; manually seed first")
    return compact_catalog(repo, retained.values())

def refresh(repo, directory, public, version=None):
    if not public:
        raise ValueError("trusted distribution public key required")
    previous = prior_index(repo, public, initial=version is not None)
    selected = None
    if version:
        # The artifact preparation ran before protected-environment approval.
        # Revalidate the bytes against current GitHub origin before publishing.
        selected = normalize(api(repo, "/tags/" + version))
        if selected is None or selected["tag_name"] != version:
            raise ValueError("selected release changed or is incomplete")
        root = directory / "releases" / "download" / version
        if {p.name for p in root.iterdir()} != {a["name"] for a in selected["assets"]}:
            raise ValueError("selected release asset set changed")
        for asset in selected["assets"]:
            verify_asset(root, asset)
        verify_pairs(root, selected)
        stage = json.loads((directory / "distribution-index.json").read_bytes())
        bootstrap = stage["bootstrap"]
        commit = bootstrap["source_sha"]
        if (not re.fullmatch(r"[a-f0-9]{40}", commit)
                or bootstrap["path"] != f"bootstrap/{commit}/bootstrap-server.sh"):
            raise ValueError("invalid staged bootstrap identity")
        verify_asset(directory / Path(bootstrap["path"]).parent,
                     {"name": "bootstrap-server.sh", "digest": bootstrap["digest"], "size": bootstrap["size"]})
    else:
        # A refresh must not advertise a bootstrap script that has never been mirrored.
        bootstrap = previous["bootstrap"]
        directory.mkdir()
    fresh = mirrored_catalog(repo, previous, selected)
    fresh["bootstrap"] = bootstrap
    (directory / "distribution-index.json").write_text(json.dumps(fresh, separators=(",", ":")) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--directory", required=True, type=Path)
    parser.add_argument("--version", help="Fixed selected release for manual initial sync")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repo) or (args.version and not TAG.fullmatch(args.version)):
        parser.error("OWNER/REPO and fixed version required")
    refresh(args.repo, args.directory, os.environ.get(PUBLIC, ""), args.version)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Real loopback OCI copy/pull contract; run only on a disposable Docker CI runner."""
import gzip
import hashlib
import io
import json
from pathlib import Path
import platform
import subprocess
import tarfile
import tempfile
import time
import urllib.request

INDEX = "application/vnd.oci.image.index.v1+json"
MANIFEST = "application/vnd.oci.image.manifest.v1+json"
LABELS = {"org.opencontainers.image.version": "server-v0.0.1",
          "org.opencontainers.image.revision": "a" * 40}


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(*args):
    return subprocess.check_output(args, timeout=120)


def digest(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def layout(root):
    blobs = root / "blobs" / "sha256"
    blobs.mkdir(parents=True)

    def descriptor(data, media):
        d = digest(data)
        (blobs / d.split(":")[1]).write_bytes(data)
        return {"mediaType": media, "digest": d, "size": len(data)}

    def encode(value):
        return json.dumps(value, separators=(",", ":")).encode()

    entries = []
    for arch in ("amd64", "arm64"):
        # Distinct valid tar layers/configs; foreign binaries never execute.
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w") as tar:
            data = arch.encode()
            member = tarfile.TarInfo("platform.txt")
            member.size = len(data)
            tar.addfile(member, io.BytesIO(data))
        raw = stream.getvalue()
        layer = descriptor(gzip.compress(raw, mtime=0), "application/vnd.oci.image.layer.v1.tar+gzip")
        config = descriptor(encode({"architecture": arch, "os": "linux",
                                    "config": {"Labels": LABELS},
                                    "rootfs": {"type": "layers", "diff_ids": [digest(raw)]}}),
                            "application/vnd.oci.image.config.v1+json")
        child = descriptor(encode({"schemaVersion": 2, "mediaType": MANIFEST,
                                   "config": config, "layers": [layer]}), MANIFEST)
        child["platform"] = {"architecture": arch, "os": "linux"}
        entries.append(child)
    index = descriptor(encode({"schemaVersion": 2, "mediaType": INDEX, "manifests": entries}), INDEX)
    index["annotations"] = {"org.opencontainers.image.ref.name": "fixture"}
    (root / "oci-layout").write_bytes(encode({"imageLayoutVersion": "1.0.0"}))
    (root / "index.json").write_bytes(encode({"schemaVersion": 2, "manifests": [index]}))
    return index["digest"], entries


def registry(containers):
    container = run("docker", "run", "-d", "-p", "127.0.0.1::5000", "registry:2.8.3").decode().strip()
    containers.append(container)
    address = run("docker", "port", container, "5000/tcp").decode().strip()
    require(address.startswith("127.0.0.1:"), "registry must be loopback-only")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        try:
            with opener.open("http://" + address + "/v2/", timeout=2) as response:
                require(response.status == 200, "registry readiness response")
            return address + "/p2wlan/server"
        except OSError:
            time.sleep(0.25)
    raise RuntimeError("local registry did not become ready")


def copy(source, destination):
    run("skopeo", "copy", "--all", "--preserve-digests",
        "--src-tls-verify=false", "--dest-tls-verify=false", source, destination)


def inspect_raw(reference):
    return run("skopeo", "inspect", "--tls-verify=false", "--raw", "docker://" + reference)


def main():
    containers, pulled = [], []
    try:
        with tempfile.TemporaryDirectory(prefix="p2wlan-oci-smoke-") as tmp:
            root = Path(tmp)
            index, platforms = layout(root)
            origin, mirror = registry(containers), registry(containers)
            copy("oci:" + str(root) + ":fixture", "docker://" + origin + ":fixture")
            copy("docker://" + origin + "@" + index, "docker://" + mirror + ":fixture")
            for remote in (origin, mirror):
                require(digest(inspect_raw(remote + ":fixture")) == index, "tag index bytes drift")
                require(digest(inspect_raw(remote + "@" + index)) == index, "digest index bytes drift")
                for child in platforms:
                    child_ref = remote + "@" + child["digest"]
                    raw = inspect_raw(child_ref)
                    require(digest(raw) == child["digest"], "platform manifest bytes drift")
                    config = json.loads(run("skopeo", "inspect", "--tls-verify=false", "--config", "docker://" + child_ref))
                    require(config["architecture"] == child["platform"]["architecture"], "platform mismatch")
                    require(config["config"]["Labels"] == LABELS, "OCI release labels drift")
            native = {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()]
            reference = mirror + "@" + index
            run("docker", "pull", "--platform", "linux/" + native, reference)
            pulled.append(reference)
            metadata = json.loads(run("docker", "image", "inspect", reference))[0]
            require(reference in metadata["RepoDigests"], "installer's expected RepoDigest absent")
            require(metadata["Architecture"] == native, "native pull chose wrong platform")
            require(metadata["Config"]["Labels"] == LABELS, "native release labels drift")
            print("PASS: real multiarch copy, exact index + both children, native Docker digest pull")
    finally:
        if pulled:
            subprocess.run(["docker", "image", "rm", *pulled], timeout=30, check=False)
        if containers:
            subprocess.run(["docker", "rm", "-f", *containers], timeout=30, check=True)


if __name__ == "__main__":
    main()

"""Generate bounded fictional Git pack fixtures and independently verify every blob."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess

SIZE = 65536
VERSIONS = 8


def digest(data):
    return hashlib.sha256(data).hexdigest()


def stream(label, length):
    return b"".join(hashlib.sha256(f"{label}:{i}".encode("ascii")).digest()
                    for i in range((length + 31) // 32))[:length]


def git(root, *args, data=None):
    env = dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
               GIT_AUTHOR_NAME="Fixture Author", GIT_AUTHOR_EMAIL="fixture@example.invalid",
               GIT_COMMITTER_NAME="Fixture Author", GIT_COMMITTER_EMAIL="fixture@example.invalid",
               GIT_AUTHOR_DATE="2020-01-01T00:00:00Z", GIT_COMMITTER_DATE="2020-01-01T00:00:00Z",
               GIT_TERMINAL_PROMPT="0")
    return subprocess.run(["git", "-C", str(root), "-c", "core.autocrlf=false", "-c",
                           "commit.gpgsign=false", *args], input=b"" if data is None else data, capture_output=True,
                          check=True, timeout=30, env=env).stdout


def init(root):
    root.mkdir()
    git(root, "init", "--object-format=sha1", "-b", "main")


def main(root):
    root.mkdir(parents=True, exist_ok=False)
    cells = []
    for entropy in ("repeated", "varied"):
        src = root / ("source-" + entropy)
        init(src)
        block = stream("base-" + entropy, SIZE // 8 if entropy == "repeated" else SIZE)
        body = bytearray(block * (SIZE // len(block)))
        expected = {}
        for i in range(VERSIONS):
            body[1024 * i:1024 * i + 512] = stream(f"patch-{i}", 512)
            raw = bytes(body)
            (src / "sample.bin").write_bytes(raw)
            oid = hashlib.sha1(f"blob {len(raw)}\0".encode("ascii") + raw).hexdigest()
            expected[oid] = {"oid": oid, "bytes": len(raw), "sha256": digest(raw)}
            git(src, "add", "sample.bin")
            git(src, "commit", "-m", f"Fixture {i}")
        head = git(src, "rev-parse", "HEAD").decode().strip()
        for shape in ("full", "delta"):
            name = entropy + "-" + shape
            repo = root / name
            init(repo)
            opts = ["--window=0", "--depth=0"] if shape == "full" else ["--window=16", "--depth=16"]
            pack = git(src, "pack-objects", "--stdout", "--all", "--threads=1",
                       "--no-reuse-delta", "--no-reuse-object", "--delta-base-offset", *opts)
            git(repo, "index-pack", "--strict", "--stdin", data=pack)
            git(repo, "update-ref", "refs/heads/main", head)
            git(repo, "fsck", "--full", "--strict")
            indices = list((repo / ".git/objects/pack").glob("*.idx"))
            assert len(indices) == 1
            assert indices[0].with_suffix(".pack").read_bytes() == pack
            records = [line.split() for line in git(repo, "verify-pack", "-v", str(indices[0])).decode().splitlines()]
            delta_oids = [r[0] for r in records if len(r) == 7 and r[0] in expected]
            assert bool(delta_oids) == (shape == "delta"), (name, delta_oids)
            for oid, row in expected.items():
                content = git(repo, "cat-file", "blob", oid)
                assert len(content) == row["bytes"] and digest(content) == row["sha256"]
            selected = list(dict.fromkeys([next(iter(expected)), next(reversed(expected)), *delta_oids[:1]]))
            cells.append({"cell": name, "packBytes": len(pack), "packSha256": digest(pack),
                          "objects": len([r for r in records if len(r) >= 5 and len(r[0]) == 40]),
                          "deltaBlobs": len(delta_oids), "nativeVerifiedBlobs": len(expected),
                          "selected": [expected[oid] for oid in selected]})
    receipt = {"schema": "fictional-git-pack-matrix-v1", "git": git(root, "--version").decode().strip(),
               "bytesPerBlob": SIZE, "versions": VERSIONS, "cells": cells}
    (root / "matrix.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"cells": [{k: v for k, v in c.items() if k != "selected"} for c in cells]}, indent=2))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("root", type=Path)
    main(p.parse_args().root.resolve())

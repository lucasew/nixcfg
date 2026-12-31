#!/usr/bin/env python3
"""Extract boxd's runtime files from the release OCI image.

The boxd release is only published as an OCI image. We unpack it at build
time (the image is a fixed-output derivation pinned by digest) and keep just
the binaries and the share tree, so the services can run directly from the
Nix store without a container runtime.
"""

import json
import os
import shutil
import sys
import tarfile

src, out = sys.argv[1:3]

with open(os.path.join(src, "manifest.json"), encoding="utf-8") as fh:
    manifest = json.load(fh)
if not manifest:
    raise SystemExit("boxd image manifest is empty")

WANTED = ("usr/local/bin", "usr/local/share/boxd")


def wanted(name):
    name = name.removeprefix("./").rstrip("/")
    return any(name == root or name.startswith(root + "/") for root in WANTED)


def remove(path):
    if os.path.islink(path) or os.path.isfile(path):
        os.unlink(path)
    elif os.path.isdir(path):
        shutil.rmtree(path)


for layer in manifest[0]["Layers"]:
    with tarfile.open(os.path.join(src, layer)) as archive:
        for member in archive:
            name = member.name.removeprefix("./")
            parent, base = os.path.split(name)

            # OCI whiteouts delete files from earlier layers.
            if base == ".wh..wh..opq":
                target = os.path.join(out, parent)
                if os.path.isdir(target):
                    for child in os.listdir(target):
                        remove(os.path.join(target, child))
                continue
            if base.startswith(".wh."):
                remove(os.path.join(out, parent, base[len(".wh.") :]))
                continue

            if wanted(name):
                archive.extract(member, out, filter="tar")

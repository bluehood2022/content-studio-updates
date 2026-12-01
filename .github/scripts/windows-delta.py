"""Transfer only new electron-builder blocks when uploading a large Windows release."""
from contextlib import nullcontext
import argparse
import gzip
import hashlib
import json
from pathlib import Path


def blocks(path):
    with gzip.open(path, "rt") as stream:
        info = json.load(stream)
    if info["version"] != "2" or len(info["files"]) != 1:
        raise ValueError("Unsupported block map")
    file = info["files"][0]
    if file["offset"] != 0 or file["name"] != "file":
        raise ValueError("Unexpected artifact layout")
    offset = 0
    for digest, size in zip(file["checksums"], file["sizes"], strict=True):
        if size <= 0 or size > 4 * 1024 * 1024:
            raise ValueError("Invalid block size")
        yield (digest, size), offset
        offset += size


def transfer(args):
    previous = dict(blocks(args.old_map))
    digest = hashlib.sha256()
    with args.input.open("rb") as source, args.delta.open("wb" if args.create else "rb") as delta:
        with (args.output.open("xb") if args.output else nullcontext()) as output:
            for key, _ in blocks(args.new_map):
                length = key[1]
                if args.create:
                    block = source.read(length)
                    if key not in previous:
                        delta.write(block)
                elif key in previous:
                    source.seek(previous[key])
                    block = source.read(length)
                else:
                    block = delta.read(length)
                if len(block) != length:
                    raise ValueError("Truncated artifact")
                digest.update(block)
                if not args.create:
                    output.write(block)
            if (source if args.create else delta).read(1):
                raise ValueError("Unexpected trailing data")
    if digest.hexdigest() != args.sha256:
        raise ValueError("Installer SHA-256 mismatch")
    print("Verified Windows installer", args.sha256)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--create", action="store_true")
    for arg in ["old-map", "new-map", "input", "delta", "output"]:
        parser.add_argument("--" + arg, type=Path, required=arg != "output")
    parser.add_argument("--sha256", required=True)
    args = parser.parse_args()
    if not args.create and args.output is None:
        parser.error("--output is required to reconstruct an installer")
    transfer(args)

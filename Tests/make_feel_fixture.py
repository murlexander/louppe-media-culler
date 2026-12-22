#!/usr/bin/env python3
"""Build the disposable folders that Tests/run_feel_tests.sh opens.

APFS clones of one 40 MP JPEG, one RAF and two JPEG XLs, each with its own
capture date, so 17,000 files cost only the patched blocks on disk. Existing
folders are reused; delete ~/.louppe-perf/feel/<name> to rebuild one.
"""
import ctypes
import datetime
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys

PERF = pathlib.Path.home() / ".louppe-perf"
FEEL = PERF / "feel"
RAF = PERF / "fixture" / "XT505561.RAF"
JXLS = [PERF / "camera-media" / "XT505426.jxl", PERF / "camera-media" / "XT505760.jxl"]
DATE = re.compile(rb"20\d\d:\d\d:\d\d \d\d:\d\d:\d\d")
ISO_DATE = re.compile(rb"20\d\d-\d\d-\d\dT\d\d:\d\d:\d\d")
# Bump when the layout below changes; a folder with another version is rebuilt.
VERSION = "1"
libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)


def clone(source, target):
    if libc.clonefile(os.fsencode(source), os.fsencode(target), 0) != 0:
        raise OSError(ctypes.get_errno(), "clonefile", str(target))


def plain_exif(source, target):
    """JPEG XL keeps Exif Brotli-compressed; store it plain so clones can be dated in place."""
    data, out, offset = source.read_bytes(), bytearray(), 0
    while offset < len(data):
        size, kind = struct.unpack(">I4s", data[offset:offset + 8])
        size = size or len(data) - offset
        box = data[offset:offset + size]
        if kind == b"brob":
            body = subprocess.run(["brotli", "-dc"], input=box[12:], stdout=subprocess.PIPE, check=True).stdout
            box = struct.pack(">I4s", len(body) + 8, box[8:12]) + body
        out += box
        offset += size
    target.write_bytes(out)


def seeds():
    folder = FEEL / "seeds"
    folder.mkdir(parents=True, exist_ok=True)
    jpeg = folder / "seed.JPG"
    if not jpeg.exists():
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "92", str(RAF), "--out", str(jpeg)],
                       check=True, stdout=subprocess.DEVNULL)
    raf = folder / "seed.RAF"
    if not raf.exists():
        clone(RAF, raf)
    jxls = []
    for index, source in enumerate(JXLS):
        jxl = folder / f"seed{index}.jxl"
        if not jxl.exists():
            plain_exif(source, jxl)
        jxls.append(jxl)
    result = {}
    for kind, paths in (("JPG", [jpeg]), ("RAF", [raf]), ("jxl", jxls)):
        result[kind] = []
        for path in paths:
            data = path.read_bytes()
            exif = [match.start() for match in DATE.finditer(data)]
            if not exif:
                sys.exit(f"{path} has no EXIF date to patch")
            result[kind].append((path, exif, [match.start() for match in ISO_DATE.finditer(data)]))
    return result


def photo(sources, kind, number, folder, taken):
    path, exif, iso = sources[kind][number % len(sources[kind])]
    target = folder / f"XT{number:06d}.{kind}"
    clone(path, target)
    with open(target, "r+b", buffering=0) as handle:
        for offsets, text in ((exif, taken.strftime("%Y:%m:%d %H:%M:%S")), (iso, taken.strftime("%Y-%m-%dT%H:%M:%S"))):
            for offset in offsets:
                handle.seek(offset)
                handle.write(text.encode())
    stamp = taken.timestamp()
    os.utime(target, (stamp, stamp))


def build(name, folders):
    """`folders` yields (relative folder, [(kind, taken)])."""
    root, marker = FEEL / name, FEEL / f"{name}.version"
    if marker.exists() and marker.read_text() == VERSION and root.is_dir():
        print(f"{root}: reused")
        return
    if root.exists():
        shutil.rmtree(root)
    sources, number = seeds(), 0
    for relative, photos in folders:
        folder = root / relative
        folder.mkdir(parents=True, exist_ok=True)
        for kind, taken in photos:
            photo(sources, kind, number, folder, taken)
            number += 1
    marker.write_text(VERSION)
    print(f"{root}: {number} files")


def small():
    """One flat folder: 600 JPEG, then 200 RAF, then 200 JPEG XL, over five shooting days."""
    start = datetime.datetime(2026, 8, 24, 9, 0, 0)
    kinds = ["JPG"] * 600 + ["RAF"] * 200 + ["jxl"] * 200
    yield ".", [(kind, start + datetime.timedelta(days=index // 200, seconds=index % 200 * 47))
                for index, kind in enumerate(kinds)]


def archive():
    """17,000 files in 650 shoot folders over three years; types run in blocks of ten folders."""
    start, sizes = datetime.datetime(2023, 9, 1, 8, 0, 0), [27 if index < 100 else 26 for index in range(650)]
    sizes[-1] += 17_000 - sum(sizes)
    for index, size in enumerate(sizes):
        day = start + datetime.timedelta(days=index * 1.75)
        kind = ["JPG", "JPG", "RAF", "JPG", "jxl"][index // 10 % 5]
        yield f"{day:%Y}/{day:%Y.%m.%d} shoot {index:03d}", [
            (kind, day + datetime.timedelta(seconds=photo * 41)) for photo in range(size)]


if __name__ == "__main__":
    if shutil.disk_usage(PERF).free < 20_000_000_000:
        sys.exit("Less than 20 GB free; not building fixtures")
    build("small", small())
    build("archive", archive())

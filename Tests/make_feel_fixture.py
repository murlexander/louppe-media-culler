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
# A Capture One export: Exif, XMP and an IPTC block.
EXPORT = PERF / "fixture" / "FRAME_0000.JPG"
JXLS = [PERF / "camera-media" / "XT505426.jxl", PERF / "camera-media" / "XT505760.jxl"]
DATE = re.compile(rb"20\d\d:\d\d:\d\d \d\d:\d\d:\d\d")
# Date and time in an IPTC block: datasets 2:55 and 2:62, 2:60 and 2:63.
IPTC_DATE = re.compile(rb"\x1c\x02[\x37\x3e]\x00\x08(?=20\d{6})")
IPTC_TIME = re.compile(rb"\x1c\x02[\x3c\x3f]\x00\x0b(?=\d{6})")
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
    for kind, paths in (("JPG", [jpeg]), ("RAF", [raf]), ("jxl", jxls), ("export", [EXPORT])):
        result[kind] = []
        for path in paths:
            data = path.read_bytes()
            exif = [match.start() for match in DATE.finditer(data)]
            if not exif:
                sys.exit(f"{path} has no EXIF date to patch")
            result[kind].append((path, [
                (exif, "%Y:%m:%d %H:%M:%S"),
                ([match.start() for match in ISO_DATE.finditer(data)], "%Y-%m-%dT%H:%M:%S"),
                ([match.end() for match in IPTC_DATE.finditer(data)], "%Y%m%d"),
                ([match.end() for match in IPTC_TIME.finditer(data)], "%H%M%S"),
            ]))
    return result


def photo(sources, kind, number, folder, taken):
    path, dates = sources[kind][number % len(sources[kind])]
    target = folder / f"XT{number:06d}.{'JPG' if kind == 'export' else kind}"
    clone(path, target)
    with open(target, "r+b", buffering=0) as handle:
        for offsets, form in dates:
            for offset in offsets:
                handle.seek(offset)
                handle.write(taken.strftime(form).encode())
    stamp = taken.timestamp()
    os.utime(target, (stamp, stamp))


def build(name, folders):
    """`folders` yields (relative folder, [(kind, taken)])."""
    root, marker = FEEL / name, FEEL / f"{name}.version"
    if marker.exists() and marker.read_text() == VERSION and root.is_dir():
        print(f"{root}: reused")
        return
    if shutil.disk_usage(PERF).free < 20_000_000_000:
        sys.exit("Less than 20 GB free; not building fixtures")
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


def exports():
    """1,000 exported JPEGs that carry an IPTC block, which ImageIO reads one at a time."""
    start = datetime.datetime(2026, 8, 24, 9, 0, 0)
    yield ".", [("export", start + datetime.timedelta(seconds=index * 47)) for index in range(1_000)]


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
    build("small", small())
    build("archive", archive())
    build("exports", exports())

#!/usr/bin/env python3
"""Host test for the pure C tar.gz extractor in ePhone/Services/TarGzExtract.c.

Compiles the extractor with the system C compiler and zlib, then checks:
  - regular files, directories and long paths (PAX path records) extract intact
  - an archive with a ".." path is rejected
  - a truncated gzip archive is rejected
  - a GNU sparse 1.0 member extracts with its real size, data and zero holes
  - a GNU sparse 0.x member is rejected with a clear error
Runs on Linux and macOS. The app build runs this before the Xcode archive.
"""

from __future__ import annotations

import gzip
import io
import os
import pathlib
import subprocess
import sys
import tarfile
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "ePhone" / "Services" / "TarGzExtract.c"
HEADER_DIR = ROOT / "ePhone" / "Services"
HARNESS = r"""
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "TarGzExtract.h"

int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) {
        fprintf(stderr, "usage: extractor archive.tar.gz destination [cancel]\n");
        return 2;
    }
    char error[512];
    error[0] = '\0';
    volatile int cancelFlag = (argc == 4 && strcmp(argv[3], "cancel") == 0) ? 1 : 0;
    const volatile int *flag = argc == 4 ? &cancelFlag : NULL;
    int64_t count = ephone_extract_tar_gz(argv[1], argv[2], flag, error, sizeof(error));
    if (count < 0) {
        fprintf(stderr, "%s\n", error);
        return 1;
    }
    printf("%lld\n", (long long)count);
    return 0;
}
"""


def make_archive(path: pathlib.Path, entries: list[tuple[str, bytes]]) -> None:
    with tarfile.open(path, "w:gz", format=tarfile.PAX_FORMAT) as archive:
        for name, data in entries:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mtime = 0
            info.mode = 0o644
            archive.addfile(info, io.BytesIO(data))


def pad512(data: bytes) -> bytes:
    return data + b"\0" * ((512 - len(data) % 512) % 512)


def pax_record(key: str, value: str) -> bytes:
    body = f" {key}={value}\n".encode("ascii")
    length = len(body) + 1
    while len(str(length)) + len(body) != length:
        length = len(str(length)) + len(body)
    return str(length).encode("ascii") + body


def tar_header(name: str, size: int, typeflag: bytes) -> bytes:
    header = bytearray(512)
    encoded = name.encode("utf-8")
    if len(encoded) > 100:
        raise ValueError("test header name is too long")
    header[0:len(encoded)] = encoded
    header[100:108] = b"0000644\0"
    header[108:116] = b"0000000\0"
    header[116:124] = b"0000000\0"
    header[124:136] = ("%011o\0" % size).encode("ascii")
    header[136:148] = b"00000000000\0"
    header[148:156] = b"        "
    header[156:157] = typeflag
    header[257:263] = b"ustar\0"
    header[263:265] = b"00"
    checksum = sum(header)
    header[148:156] = ("%06o\0 " % checksum).encode("ascii")
    return bytes(header)


def write_sparse_archive(path: pathlib.Path, name: str, real_size: int,
                         chunks: list[tuple[int, bytes]], pax_records: list[bytes] | None = None) -> None:
    if pax_records is None:
        pax_records = [
            pax_record("GNU.sparse.major", "1"),
            pax_record("GNU.sparse.minor", "0"),
            pax_record("GNU.sparse.name", name),
            pax_record("GNU.sparse.realsize", str(real_size)),
        ]
    pax = b"".join(pax_records)
    map_text = (str(len(chunks)) + "\n"
                + "".join(f"{offset}\n{len(data)}\n" for offset, data in chunks)).encode("ascii")
    body = pad512(map_text) + b"".join(data for _, data in chunks)
    member_name = "GNUSparseFile.0/" + name.rsplit("/", 1)[-1]
    raw = b"".join([
        tar_header("PaxHeaders/sparse", len(pax), b"x"),
        pad512(pax),
        tar_header(member_name, len(body), b"0"),
        pad512(body),
        b"\0" * 1024,
    ])
    path.write_bytes(gzip.compress(raw))


def run(extractor: pathlib.Path, archive: pathlib.Path, destination: pathlib.Path, cancel: bool = False):
    command = [str(extractor), str(archive), str(destination)]
    if cancel:
        command.append("cancel")
    return subprocess.run(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="ephone-tar-test-") as temporary:
        temp = pathlib.Path(temporary)
        harness = temp / "harness.c"
        harness.write_text(HARNESS, encoding="utf-8")
        extractor = temp / "extractor"
        compiler = os.environ.get("CC", "cc")
        compile_command = [
            compiler,
            "-O2",
            "-Wall",
            "-Wextra",
            "-I",
            str(HEADER_DIR),
            str(SOURCE),
            str(harness),
            "-lz",
            "-o",
            str(extractor),
        ]
        built = subprocess.run(compile_command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if built.returncode != 0:
            print(built.stdout)
            print(built.stderr, file=sys.stderr)
            raise SystemExit("failed to compile TarGzExtract.c")

        # 1. Regular files, a directory and a path that needs a PAX record.
        long_folder = "images/" + ("long-folder-" * 8)
        entries = [
            ("images/Image", b"kernel-image-" * 2000),
            ("images/ramdisk.img", bytes(range(256)) * 700),
            (long_folder + "/note.txt", b"pax path record test\n"),
        ]
        valid = temp / "valid.tar.gz"
        make_archive(valid, entries)
        destination = temp / "valid-out"
        result = run(extractor, valid, destination)
        if result.returncode != 0:
            raise SystemExit(f"valid archive failed: {result.stderr.strip()}")
        if result.stdout.strip() != "3":
            raise SystemExit(f"expected 3 files, got {result.stdout.strip()!r}")
        for name, data in entries:
            extracted = destination / name
            if not extracted.is_file():
                raise SystemExit(f"missing extracted file: {name}")
            if extracted.read_bytes() != data:
                raise SystemExit(f"wrong bytes in extracted file: {name}")

        # 2. A path with ".." must fail and write nothing outside.
        unsafe = temp / "unsafe.tar.gz"
        make_archive(unsafe, [("../escape.txt", b"must not escape\n")])
        unsafe_destination = temp / "unsafe-out"
        result = run(extractor, unsafe, unsafe_destination)
        if result.returncode == 0:
            raise SystemExit("unsafe path archive was accepted")
        escaped = temp / "escape.txt"
        if escaped.exists():
            raise SystemExit("unsafe archive wrote outside the destination")

        # 3. A truncated gzip stream must fail, even after the tar end blocks.
        truncated = temp / "truncated.tar.gz"
        raw = valid.read_bytes()
        truncated.write_bytes(raw[:-12])
        truncated_destination = temp / "truncated-out"
        result = run(extractor, truncated, truncated_destination)
        if result.returncode == 0:
            raise SystemExit("truncated gzip archive was accepted")

        # 4. A set cancellation flag stops the extraction with a cancel message.
        cancelled_destination = temp / "cancelled-out"
        result = run(extractor, valid, cancelled_destination, cancel=True)
        if result.returncode == 0:
            raise SystemExit("cancelled extraction was accepted")
        if "Cancelled." not in result.stderr:
            raise SystemExit(f"cancelled extraction gave the wrong message: {result.stderr.strip()}")
        if cancelled_destination.exists() and any(cancelled_destination.rglob("*")):
            raise SystemExit("cancelled extraction wrote files")

        # 5. A GNU sparse 1.0 member must write its real size, chunks and holes.
        sparse_real = 1_048_576
        chunks = [(0, b"A" * 4096), (500_000, b"B" * 8192), (1_044_480, b"C" * 4096)]
        sparse_name = "openharmony/images/userdata.img"
        sparse_archive = temp / "sparse.tar.gz"
        write_sparse_archive(sparse_archive, sparse_name, sparse_real, chunks)
        sparse_destination = temp / "sparse-out"
        result = run(extractor, sparse_archive, sparse_destination)
        if result.returncode != 0:
            raise SystemExit(f"GNU sparse 1.0 archive failed: {result.stderr.strip()}")
        extracted = sparse_destination / sparse_name
        if not extracted.is_file():
            raise SystemExit(f"sparse member was not written to GNU.sparse.name: {sparse_name}")
        data = extracted.read_bytes()
        if len(data) != sparse_real:
            raise SystemExit(f"sparse file has size {len(data)}, expected {sparse_real}")
        expected = bytearray(sparse_real)
        for offset, chunk in chunks:
            expected[offset:offset + len(chunk)] = chunk
        if data != bytes(expected):
            raise SystemExit("sparse file contents do not match chunks and zero holes")

        # 6. A GNU sparse 0.x member must be rejected, not written broken.
        old_sparse = temp / "old-sparse.tar.gz"
        write_sparse_archive(
            old_sparse,
            "userdata.img",
            1_048_576,
            [(0, b"D" * 4096)],
            pax_records=[
                pax_record("GNU.sparse.size", "1048576"),
                pax_record("GNU.sparse.numblocks", "1"),
                pax_record("GNU.sparse.offset", "0"),
                pax_record("GNU.sparse.numbytes", "4096"),
            ],
        )
        old_destination = temp / "old-sparse-out"
        result = run(extractor, old_sparse, old_destination)
        if result.returncode == 0:
            raise SystemExit("unsupported GNU sparse 0.x archive was accepted")
        if "unsupported GNU sparse format" not in result.stderr:
            raise SystemExit(f"unsupported sparse archive gave the wrong message: {result.stderr.strip()}")

    print("tar.gz extractor tests passed: valid, PAX long path, unsafe path, truncated gzip, cancel, GNU sparse 1.0, unsupported sparse")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

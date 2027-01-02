#! /usr/bin/env bash
# cspell:words armeabi ELFCLASS filesz infolist lhdr memsz paddr phentsize phnum phoff vaddr zipalign

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/check-android-page-size.bash FILE.aab|FILE.apk

Checks that an Android App Bundle (.aab) or APK (.apk) supports 16 KB memory
page sizes on 64-bit devices (arm64-v8a and x86_64):
  1. The archive contains at least one 64-bit ELF shared library (.so).
  2. Every 64-bit ELF shared library has PT_LOAD segments with p_align >= 0x4000
     (16 KB, power of two) and p_offset congruent to p_vaddr modulo 16 KB.
  3. In an .apk, every uncompressed (STORED) 64-bit .so entry starts on a 16 KB
     boundary inside the ZIP archive (zipalign -P 16).

Exits 0 when clean, 1 with one line per violation otherwise.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi
if [[ $# -ne 1 ]]; then
    usage >&2
    exit 2
fi

archive="$1"
if [[ ! -f "${archive}" ]]; then
    echo "Android 16 KB page-size check: '${archive}' does not exist." >&2
    exit 1
fi

case "${archive}" in
    *.aab|*.apk) ;;
    *)
        echo "Android 16 KB page-size check: '${archive}' is neither an .aab nor an .apk." >&2
        exit 2
        ;;
esac

python3 - "${archive}" <<'PY'
import os
import struct
import sys
import zipfile

PAGE_16K = 0x4000
PT_LOAD = 1
ELFCLASS32 = 1
ELFCLASS64 = 2

archive_path = sys.argv[1]
is_apk = archive_path.lower().endswith(".apk")
violations: list[str] = []
checked_64 = 0

if not zipfile.is_zipfile(archive_path):
    print(f"Android 16 KB page-size check: '{archive_path}' is not a valid ZIP archive.", file=sys.stderr)
    sys.exit(1)

with open(archive_path, "rb") as raw_fp, zipfile.ZipFile(archive_path, "r") as zf:
    for info in sorted(zf.infolist(), key=lambda item: item.filename):
        name = info.filename
        if info.is_dir() or not name.endswith(".so"):
            continue

        data = zf.read(name)
        if len(data) < 64 or data[:4] != b"\x7fELF":
            violations.append(f"{name}: not a valid ELF shared library")
            continue

        ei_class = data[4]
        ei_data = data[5]
        if ei_data not in (1, 2):
            violations.append(f"{name}: invalid ELF endianness ({ei_data})")
            continue
        endian = "<" if ei_data == 1 else ">"

        is_64_abi_dir = "/arm64-v8a/" in f"/{name}" or "/x86_64/" in f"/{name}"
        if ei_class == ELFCLASS32:
            if is_64_abi_dir:
                violations.append(f"{name}: 32-bit ELF placed in a 64-bit ABI directory")
            continue
        if ei_class != ELFCLASS64:
            violations.append(f"{name}: unsupported ELF class ({ei_class})")
            continue

        checked_64 += 1
        e_phoff, = struct.unpack_from(endian + "Q", data, 32)
        e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 54)
        if e_phentsize < 56 or e_phoff + (e_phentsize * e_phnum) > len(data):
            violations.append(f"{name}: truncated or malformed 64-bit ELF program header table")
            continue

        load_count = 0
        for idx in range(e_phnum):
            off = e_phoff + (idx * e_phentsize)
            p_type, p_flags, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align = struct.unpack_from(
                endian + "2I6Q", data, off
            )
            if p_type != PT_LOAD:
                continue
            load_count += 1
            if p_align < PAGE_16K or (p_align & (p_align - 1)) != 0:
                violations.append(
                    f"{name}: PT_LOAD[{idx}] p_align=0x{p_align:x} (must be a power of two >= 0x4000)"
                )
            if (p_offset % PAGE_16K) != (p_vaddr % PAGE_16K):
                violations.append(
                    f"{name}: PT_LOAD[{idx}] p_offset=0x{p_offset:x} and p_vaddr=0x{p_vaddr:x} "
                    "are not congruent modulo 16 KB (0x4000)"
                )

        if load_count == 0:
            violations.append(f"{name}: 64-bit ELF has no PT_LOAD segments")

        if is_apk and info.compress_type == zipfile.ZIP_STORED:
            raw_fp.seek(info.header_offset)
            lhdr = raw_fp.read(30)
            if len(lhdr) < 30 or lhdr[:4] != b"PK\x03\x04":
                violations.append(f"{name}: corrupt local ZIP header at 0x{info.header_offset:x}")
                continue
            name_len, extra_len = struct.unpack("<2H", lhdr[26:30])
            data_offset = info.header_offset + 30 + name_len + extra_len
            if (data_offset % PAGE_16K) != 0:
                violations.append(
                    f"{name}: uncompressed APK entry offset 0x{data_offset:x} is not 16 KB-aligned "
                    f"(offset % 16384 = {data_offset % PAGE_16K})"
                )

if checked_64 == 0 and not violations:
    violations.append("archive contains no 64-bit ELF shared libraries (.so)")

if violations:
    print(
        f"Android 16 KB page-size check failed for {os.path.basename(archive_path)}:",
        file=sys.stderr,
    )
    for item in violations:
        print(f"  - {item}", file=sys.stderr)
    sys.exit(1)

print(
    f"OK: {archive_path} passes the 16 KB page-size check ({checked_64} 64-bit shared libraries verified)."
)
PY
